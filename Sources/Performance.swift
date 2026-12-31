import Foundation
import Darwin

/// The app retains only the dry voice and musical events of a temporary score.
/// Both the mouth and the audio callback read the same immutable PCM prefix.
final class Performance {
    let song:ScoreSong
    let stream:VocalStream
    let prebuffer:Int
    private let syllables:[(start:Int,end:Int,text:String)]
    private static let hop=ScoreTimeline.rate/100
    private let flow=NSCondition()
    private var playingAt:Int?
    private var cancelled=false

    init?(id:String,score:PetScore) {
        guard let frames=score.vocalPlan["end"] as? Int, frames>0,
              let words=score.vocalPlan["syllables"] as? [PetJSON] else{return nil}
        song=score.song(id)
        stream=VocalStream(count:frames)
        var syllables=[(Int,Int,String)]()
        for word in words {
            guard let notes=word["notes"] as? [[String:Int]],let first=notes.first?["on"],
                  let last=notes.last?["off"],let lyric=word["lyric"] as? String else{return nil}
            syllables.append((first,last,lyric))
        }
        guard let first=syllables.first else{return nil}
        self.syllables=syllables
        // An instrumental introduction alone can never make the score ready.
        let rate=ScoreTimeline.rate
        prebuffer=min(frames,max(3*rate/2,first.0+rate/4))
    }
    var buffering:Bool {stream.available<stream.count}

    // Only the producer may wait here. The UI updates the cursor without
    // touching either pipe. nil lets an unplayed score finish in the background.
    func playhead(_ frame:Int?) {
        flow.lock()
        playingAt=frame.map{min(stream.count,max(0,$0))}
        flow.signal()
        flow.unlock()
    }
    fileprivate func cancelRead() {
        flow.lock()
        cancelled=true
        flow.signal()
        flow.unlock()
    }
    fileprivate func allowance(after bytes:Int)throws -> Int {
        flow.lock()
        defer {flow.unlock()}
        let rate=ScoreTimeline.rate
        while !cancelled {
            let end=playingAt.map{min(stream.count,max(syllables[0].start+4*rate,$0+10*rate))} ?? stream.count
            let remaining=end*MemoryLayout<Float>.size-bytes
            if remaining>0 {return remaining}
            flow.wait()
        }
        throw CancellationError()
    }
    fileprivate func audible(from start:Int,to end:Int)->Bool {
        for word in syllables {
            if word.start>=end {break}
            if word.end>start && stream.rms(max(word.start,start),min(word.end,end))>0.003 {return true}
        }
        return false
    }
    /// Aggregate signal check over the original primary lyric windows.
    /// This cannot tell whether an individual pronunciation was intelligible.
    func coverage()->(total:Int,active:Int) {
        var active=0
        for word in syllables where stream.rms(word.start,word.end)>0.003 {active+=1}
        return (syllables.count,active)
    }
    func mouth(at frame:Int)->Double {
        let h=Self.hop
        guard frame>=0,frame<stream.available else{return 0}
        let rms=stream.rms(frame-2*h,frame+3*h)
        return min(1,sqrt(max(0,rms-0.003)*4.5))
    }
    func index(at frame:Int)->Int? {
        syllables.firstIndex{$0.start<=frame && frame<$0.end}
    }
    func caption(at frame:Int)->String {
        guard let i=index(at:frame) else{return ""}
        return syllables[i].text
    }
}

/// A pipe may split even a single float across reads. Admit validated samples
/// exactly once. Only the producer queue touches this object.
struct VoiceReader {
    let output:Performance
    private var pending=Data()
    private var audible=false
    private var playable=false
    private var nextReport=0
    static let step=ScoreTimeline.rate/4
    init(_ output:Performance) {self.output=output}
    var complete:Bool {pending.isEmpty && audible && !output.buffering}
    mutating func receive(_ data:Data,progress:(Int,Bool)->Void)throws {
        let size=MemoryLayout<Float>.size
        pending.append(data)
        let length=pending.count/size
        if length==0 {return}
        var samples=[Float](repeating:0,count:length)
        _=samples.withUnsafeMutableBytes{pending.copyBytes(to:$0)}
        pending.removeFirst(length*size)
        guard output.stream.append(samples) else{throw CocoaError(.fileReadCorruptFile)}
        let n=output.stream.available
        if !audible {audible=output.audible(from:n-length,to:n)}
        let ready=audible && n>=output.prebuffer
        if n>=nextReport || n==output.stream.count || ready != playable {
            playable=ready
            progress(n,ready)
            nextReport=(n/Self.step+1)*Self.step
        }
    }
}

/// One local worker serves consecutive scores. Paths are fixed at build time
/// in the personal edition. The Host cannot supply files or command arguments.
private final class VoiceWorker {
    let process=Process()
    private let source:FileHandle, sink:FileHandle, statusReader:FileHandle
    private let statusLock=NSLock()
    private var statusScope:ScopedProgress?
    private var statusCallback:((VoiceProgress)->Void)?

    init()throws {
        guard let root=PetLocal.root else{throw CocoaError(.fileNoSuchFile)}
        let script=root.appendingPathComponent("DafeiyuMCP/Voice/seed_singer.py")
        let python=root.appendingPathComponent("work/SeedVCTrial/.venv/bin/python")
        guard FileManager.default.isReadableFile(atPath:script.path),
              FileManager.default.isExecutableFile(atPath:python.path) else{throw CocoaError(.fileNoSuchFile)}
        let input=Pipe(), output=Pipe(), diagnostics=Pipe()
        source=input.fileHandleForWriting
        sink=output.fileHandleForReading
        statusReader=diagnostics.fileHandleForReading
        // A worker can exit while idle. A failed write must not terminate the pet.
        guard fcntl(source.fileDescriptor,F_SETNOSIGPIPE,1)==0 else{throw CocoaError(.fileWriteUnknown)}
        process.executableURL=python
        process.arguments=["-I","-B",script.path]
        process.environment=["HOME":NSHomeDirectory(),"TMPDIR":NSTemporaryDirectory(),
                            "PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LANG":"en_US.UTF-8",
                            "HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1","VECLIB_MAXIMUM_THREADS":"5"]
        process.standardInput=input
        process.standardOutput=output
        // The PCM pipe remains exact YU57 bytes. Drain telemetry independently
        // even while read() awaits the first complete audio result.
        process.standardError=diagnostics
        try process.run()
        DispatchQueue.global(qos:.utility).async { [weak self,reader=statusReader] in
            var framing=FramedProgress()
            while let bytes=try? reader.read(upToCount:4096),!bytes.isEmpty {
                for line in framing.receive(bytes) {self?.acceptStatus(line)}
            }
        }
    }
    private func acceptStatus(_ line:String) {
        statusLock.lock()
        var result:VoiceProgress?
        if var scope=statusScope {
            result=scope.consume(line)
            statusScope=scope
        }
        let callback=statusCallback
        statusLock.unlock()
        if let result {callback?(result)}
    }
    private func armStatus(_ job:String,total:Int,callback:@escaping (VoiceProgress)->Void) {
        statusLock.lock();defer{statusLock.unlock()}
        statusScope=ScopedProgress(job:job,expectedTotal:total);statusCallback=callback
    }
    private func clearStatus(_ job:String?=nil) {
        statusLock.lock();defer{statusLock.unlock()}
        if job==nil || statusScope?.job==job {statusScope=nil;statusCallback=nil}
    }
    private func read(_ maximum:Int)throws -> Data {
        guard let data=try sink.read(upToCount:maximum),!data.isEmpty else{
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }
    private func expect(_ tag:String)throws {
        var data=Data()
        while data.count<4 {data.append(try read(4-data.count))}
        guard data.elementsEqual(tag.utf8) else{throw CocoaError(.fileReadCorruptFile)}
    }
    func render(_ plan:Data,track:Performance,progressID:String,
                telemetry:@escaping (VoiceProgress)->Void,progress:(Int,Bool)->Void)throws {
        armStatus(progressID,total:track.stream.count,callback:telemetry)
        defer {clearStatus(progressID)}
        try source.write(contentsOf:plan)
        try expect("YU57")
        var reader=VoiceReader(track)
        let size=MemoryLayout<Float>.size
        let total=track.stream.count*size,step=VoiceReader.step*size
        var received=0
        while received<total {
            let limit=try track.allowance(after:received)
            let data=try read(min(limit,step-received%step))
            try reader.receive(data,progress:progress)
            received+=data.count
        }
        try expect("DONE")
        guard reader.complete else{throw CocoaError(.fileReadCorruptFile)}
    }
    func stop() {
        clearStatus()
        guard process.isRunning else{return}
        process.terminate()
        DispatchQueue.main.asyncAfter(deadline:.now()+4) { [process] in
            if process.isRunning {kill(process.processIdentifier,SIGKILL)}
        }
    }
}

/// The main queue owns the worker and job identity. Only the background task
/// reads or writes pipes. A cancelled task cannot report into its successor.
final class SingingJob {
    let scoreID:String, commandID:String
    private static var worker:VoiceWorker?
    private static var current:SingingJob?
    private var output:Performance?

    init(_ scoreID:String,_ commandID:String) {
        self.scoreID=scoreID;self.commandID=commandID
    }
    private static func acquire()throws -> VoiceWorker {
        if let worker,worker.process.isRunning {return worker}
        let fresh=try VoiceWorker()
        worker=fresh
        return fresh
    }
    static func shutdown() {
        precondition(Thread.isMainThread)
        current?.output?.cancelRead()
        current=nil
        worker?.stop()
        worker=nil
    }
    func cancel(){
        precondition(Thread.isMainThread)
        if Self.current===self {Self.shutdown()}
    }
    func start(_ score:PetScore,progress:@escaping (Performance,Int,Bool)->Void,
               telemetry:@escaping (VoiceProgress)->Void={_ in},
               completion:@escaping (Performance?,String,(total:Int,active:Int)?)->Void) throws {
        precondition(Thread.isMainThread)
        guard Self.current==nil,output==nil,let track=Performance(id:scoreID,score:score) else{
            throw CocoaError(.fileReadCorruptFile)
        }
        var selected=score.vocalPlan
        selected["voice"]=HumStyle.current.rawValue
        let progressID=UUID().uuidString
        let plan=try JSONSerialization.data(withJSONObject:["plan":selected,"progress_id":progressID])+Data([10])
        let worker=try Self.acquire()
        Self.current=self
        output=track
        DispatchQueue.main.asyncAfter(deadline:.now()+1800) { [weak self] in
            guard let self,Self.current===self else{return}
            self.cancel()
            completion(nil,"synthesis_timeout",nil)
        }
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            do {
                try worker.render(plan,track:track,progressID:progressID,telemetry:{event in
                    DispatchQueue.main.async { [self] in
                        if Self.current===self {telemetry(event)}
                    }
                }) {n,ready in
                    DispatchQueue.main.async { [self] in
                        if Self.current===self {progress(track,n,ready)}
                    }
                }
                let counts=track.coverage()
                DispatchQueue.main.async { [self] in
                    guard Self.current===self else{return}
                    Self.current=nil
                    completion(track,"",counts)
                }
            } catch {
                DispatchQueue.main.async { [self] in
                    guard Self.current===self else{return}
                    self.cancel()
                    completion(nil,"synthesis_failed",nil)
                }
            }
        }
    }
}
