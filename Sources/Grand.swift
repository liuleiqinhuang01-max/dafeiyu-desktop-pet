import AVFAudio
import Foundation
import os

/// A small, immutable control snapshot. Evaluate the waves only on key
/// transitions. No process queries, clocks or per-sample oscillators in the mixer.
struct PianoTouch: Sendable {
    var anchor = 0
    var heartBPM = 0.0, breathsPerMinute = 0.0
    var heartPhase = 0.0, breathPhase = 0.0
    var bias = 0.0, accent = 0.0, swell = 0.0, damping = 1.0

    var enabled: Bool { heartBPM > 0 }
    private func phase(_ initial: Double, _ rate: Double, _ frame: Int) -> Double {
        let turns = initial + Double(frame - anchor) * rate / (60 * Double(ScoreTimeline.rate))
        return turns - floor(turns)
    }

    // Two rounded impulses, with a smaller second beat. A chord shares a pulse.
    func heartbeat(at frame: Int) -> Double {
        let t = phase(heartPhase, heartBPM, frame)
        func peak(_ center: Double, _ width: Double) -> Double {
            let distance = abs(t - center)
            let x = min(1, min(distance, 1 - distance) / width)
            return (1 - x) * (1 - x) * (1 + 2 * x)
        }
        return peak(0, 0.15) + 0.43 * peak(0.26, 0.10)
    }

    // A slightly shorter inhale than exhale, with smooth turnarounds.
    func breath(at frame: Int) -> Double {
        let t = phase(breathPhase, breathsPerMinute, frame)
        let u = t < 0.4 ? t / 0.4 : (1 - t) / 0.6
        return 2 * u * u * (3 - 2 * u) - 1
    }

    func velocity(_ written: Int, at frame: Int) -> Int {
        guard enabled else { return written }
        let delta = bias + accent * (heartbeat(at: frame) - 0.19) + swell * breath(at: frame)
        // Keep quiet notes quiet and preserve relative voicing within a chord.
        let scale = 1 + min(16, max(-16, delta)) / 80
        return max(1, min(127, Int((Double(written) * scale).rounded())))
    }

    func release(_ normal: Double, at frame: Int) -> Double {
        guard enabled else { return normal }
        // Change only the acoustic tail after the written release.
        let rate = min(1.55, max(0.65, damping - 0.18 * breath(at: frame)))
        return 1 - (1 - normal) * rate
    }
}

/// Immutable-prefix mono PCM. One producer initializes each frame once.
/// Publishing the prefix under a lock makes earlier writes visible to readers.
/// The renderer only tries that lock once per callback and can reuse its last
/// snapshot if a publication is in progress. The copy itself holds no reader lock.
final class VocalStream: @unchecked Sendable {
    let count: Int
    private let samples: UnsafeMutablePointer<Float>
    private let writer = OSAllocatedUnfairLock()
    private let published = OSAllocatedUnfairLock(initialState: 0)

    init(count: Int) {
        self.count = max(0, count)
        samples = .allocate(capacity: max(1, count))
    }
    deinit { samples.deallocate() }  // Float is trivial. Mailbox retains retired streams.

    var available: Int { published.withLock { $0 } }

    func append(_ chunk: [Float]) -> Bool {
        writer.withLockIfAvailable {
            let start = available
            guard !chunk.isEmpty, chunk.count <= count - start,
                  chunk.allSatisfy({ $0.isFinite && abs($0) <= 1 }) else { return false }
            chunk.withUnsafeBufferPointer {
                samples.advanced(by: start).initialize(from: $0.baseAddress!, count: $0.count)
            }
            published.withLock { $0 = start + chunk.count }
            return true
        } ?? false
    }

    func rms(_ lo: Int, _ hi: Int) -> Double {
        let first = max(0, lo), end = min(hi, available)
        guard first < end else { return 0 }
        var energy = 0.0
        for i in first..<end {
            let v = Double(samples[i])
            energy += v * v
        }
        return sqrt(energy / Double(end - first))
    }

    fileprivate func snapshot(_ prior: Int) -> Int {
        published.withLockIfAvailable { $0 } ?? prior
    }
    fileprivate func sample(_ index: Int, before limit: Int) -> Float {
        index < limit ? samples[index] : 0
    }
}

/// Bundle the CC BY Salamander C5. The user can also select their own
/// installed Logic/GarageBand piano, if available on this Mac.
/// The render thread has fixed-size voice slots and never opens a file.
final class Grand {
    private struct Clip {
        let root:Int
        let left:[Float],right:[Float]
        let factor:Double
        init?(_ url:URL,root:Int){
            guard let f=try? AVAudioFile(forReading:url),f.length>8000,
                  f.processingFormat.sampleRate==44100,f.processingFormat.channelCount==2,
                  let b=AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:AVAudioFrameCount(min(f.length,159000))),
                  (try? f.read(into:b)) != nil,let d=b.floatChannelData else{return nil}
            let n=Int(b.frameLength)
            guard n>8000 else{return nil}
            self.root=root
            left=Array(UnsafeBufferPointer(start:d[0],count:n))
            right=Array(UnsafeBufferPointer(start:d[1],count:n))
            var energy=0.0,peak=0.0
            for i in 0..<min(n,12000) {
                let a=Double(d[0][i]),b=Double(d[1][i])
                energy+=a*a+b*b
                peak=max(peak,abs(a),abs(b))
            }
            let rms=sqrt(energy/Double(2*min(n,12000)))
            factor=min(0.68/max(0.1,peak),0.11/max(0.035,rms))
        }
    }
    private struct Action:Sendable {
        var key:Int?
        var velocity=0
        var serial=0
        var score:[ScoreEvent]?=nil
        // Mono, aligned to frame zero of the same performance (including count-in).
        var vocal:[Float]=[]
        var stream:VocalStream?
        var end=0
        var vocalEnd:Int {min(end,stream?.count ?? vocal.count)}
    }
    private struct Mailbox:Sendable {
        var next=Action(), retired=Action()
        var touch = PianoTouch()
        // Keep the old buffers alive until the control thread submits again.
        // One slot suffices: the render thread only swaps once per serial.
        mutating func send(_ action:Action) {
            retired=Action()
            next=action
        }
    }
    private struct Slot {
        var clip=0, pos=0.0, step=1.0
        var gain=0.0, decay=1.0
        var key=0
        var scoreID:Int = -1
    }
    private final class Player:@unchecked Sendable {
        let clips:[Clip],map:[[Int]]
        private var slots=Array(repeating:Slot(),count:32)
        private var active=Action()
        private var touch = PianoTouch()
        private var cursor=0
        private(set) var frame=0
        private(set) var ticket=0
        private(set) var pianoPeak:Float=0, voicePeak:Float=0
        // Five milliseconds of interrupted stems, copied at a switch or underrun.
        private static let fade=220
        private var releaseL=[Float](repeating:0,count:Player.fade)
        private var releaseR=[Float](repeating:0,count:Player.fade)
        private var releaseCursor=Player.fade
        private var ready=0, fadeIn=Player.fade
        private var lastL:Float=0, lastR:Float=0
        private(set) var gapFrame=0, gapFrames=0
        #if VERIFY_SCORE
        var trace=[ScoreEvent]()
        #endif
        private var counter=0
        init(clips:[Clip],map:[[Int]]){self.clips=clips;self.map=map}
        func receivePending(_ box:inout Mailbox) {
            touch = box.touch
            guard box.next.serial != active.serial else{return}
            box.retired=active
            receive(box.next)
        }
        private func voice(at index:Int)->Float {
            guard index<active.vocalEnd else{return 0}
            let v=active.stream?.sample(index,before:ready) ?? active.vocal[index]
            guard v.isFinite else{return 0}
            let edge=min(index,active.vocalEnd-1-index)
            return edge<Self.fade ? v*Float(edge)/Float(Self.fade) : v
        }
        // An underrun has no lookahead. Decay the last stereo sample into
        // silence without advancing either the piano slots or the score clock.
        private func holdTail() {
            guard frame>0, lastL != 0 || lastR != 0 else{return}
            for i in 0..<Self.fade {
                let gain=Float(Self.fade-1-i)/Float(Self.fade-1)
                releaseL[i]=lastL*gain
                releaseR[i]=lastR*gain
            }
            releaseCursor=0
        }
        func receive(_ a:Action){
            guard a.serial != active.serial else{return}
            if ticket != 0 && active.stream != nil {
                if frame<active.end && fadeIn != 0 {holdTail()}
                for i in slots.indices {slots[i]=Slot()}
            } else if ticket != 0 && frame<active.end && (active.vocalEnd>0 || a.vocalEnd>0) {
                // Continue only the already active piano slots, without firing new notes.
                // Render into fixed storage so neither the next ticket nor a stop
                // inherits the previous score's notes, clock or reported levels.
                _=mixSegment(&releaseL,&releaseR,Self.fade)
                for i in 0..<Self.fade {
                    let v=voice(at:frame+i)
                    let gain=Float(Self.fade-1-i)/Float(Self.fade-1)
                    releaseL[i]=(releaseL[i]+v)*gain
                    releaseR[i]=(releaseR[i]+v)*gain
                }
                releaseCursor=0
                for i in slots.indices {slots[i]=Slot()}
            }
            active=a
            ready=0;fadeIn=Self.fade;lastL=0;lastR=0;gapFrame=0;gapFrames=0
            if a.score != nil {
                for i in slots.indices { slots[i]=Slot() }
                ticket=a.serial; cursor=0; frame=0
                #if VERIFY_SCORE
                trace.removeAll(keepingCapacity:true)
                #endif
                return
            }
            ticket=0
            for i in slots.indices where slots[i].gain>0 {
                if slots[i].decay==1 {
                    slots[i].decay=touch.release(slots[i].key<60 ? 0.99977:0.99969, at: touch.anchor)
                }
                if let k=a.key,abs(slots[i].key-k)<3 {slots[i].decay=min(slots[i].decay,0.99935)}
            }
            guard let k=a.key,(36...84).contains(k) else{return}
            let v=min(111,max(18,touch.velocity(a.velocity, at: touch.anchor)))
            let layer=v<56 ? 0:v<82 ? 1:2
            let id=map[layer][k-36]
            let clip=clips[id]
            let amount=(0.26+0.77*pow(Double(v)/100,1.32))*clip.factor
            let shift=exp2(Double(k-clip.root)/12)
            slots[counter]=Slot(clip:id,pos:0,step:shift,gain:amount,decay:1,key:k)
            counter=(counter+1)%8
        }
        private func scoreEvent(_ e:ScoreEvent) {
            #if VERIFY_SCORE
            trace.append(ScoreEvent(frame:frame,id:e.id,pitch:e.pitch,velocity:e.velocity,on:e.on))
            #endif
            if !e.on {
                for i in slots.indices where slots[i].scoreID==e.id && slots[i].gain>0 {
                    slots[i].decay=min(slots[i].decay,touch.release(0.99977, at: frame))
                }
                return
            }
            let k=e.pitch, v=min(111,max(18,touch.velocity(e.velocity, at: frame)))
            let layer=v<56 ? 0:v<82 ? 1:2
            let id=map[layer][min(84,max(36,k))-36]
            let clip=clips[id]
            let amount=(0.26+0.77*pow(Double(v)/100,1.32))*clip.factor*0.73
            let shift=exp2(Double(k-clip.root)/12)
            // A quiet held key takes priority over any previous chord's
            // release tail, even when all 32 slots were used at the same tick.
            let slot=slots.firstIndex(where:{$0.gain<0.00004}) ?? slots.indices.min { a,b in
                let releasingA=slots[a].decay<1, releasingB=slots[b].decay<1
                if releasingA != releasingB {return releasingA}
                return slots[a].gain<slots[b].gain
            }!
            slots[slot]=Slot(clip:id,pos:0,step:shift,gain:amount,decay:1,key:k,scoreID:e.id)
        }
        func render(_ l:UnsafeMutablePointer<Float>,_ r:UnsafeMutablePointer<Float>,_ n:Int)->Bool {
            pianoPeak=0;voicePeak=0
            guard let events=active.score else{
                let silent=mixSegment(l,r,n)
                let tail=releaseStems(l,r,n)
                for i in 0..<tail {l[i]=tanh(l[i]);r[i]=tanh(r[i])}
                return silent && tail==0
            }
            let start=frame
            let take:Int
            if let stream=active.stream {
                ready=stream.snapshot(ready)
                let limit=ready<active.vocalEnd ? ready:active.end
                take=min(n,max(0,limit-start))
            } else {take=n}
            var offset=0, silent=true
            while offset<take {
                while cursor<events.count && events[cursor].frame<=frame {
                    scoreEvent(events[cursor]);cursor+=1
                }
                let next=cursor<events.count ? min(take-offset,events[cursor].frame-frame):take-offset
                if next<=0 {continue}
                if !mixSegment(l.advanced(by:offset),r.advanced(by:offset),next) {silent=false}
                frame+=next;offset+=next
            }
            // Sample the two dry stems before the original stereo soft limiter.
            // The release of a previous ticket is never metered as the new one.
            for i in 0..<take {
                let gain:Float
                if fadeIn<Self.fade {fadeIn+=1;gain=Float(fadeIn)/Float(Self.fade)}
                else {gain=1}
                l[i]*=gain;r[i]*=gain
                pianoPeak=max(pianoPeak,abs(l[i]),abs(r[i]))
                let v=voice(at:start+i)*gain
                voicePeak=max(voicePeak,abs(v))
                l[i]+=v;r[i]+=v
            }
            var tail=releaseStems(l,r,take)
            if active.stream != nil && take>0 {lastL=l[take-1];lastR=r[take-1]}
            if take<n {
                if fadeIn != 0 {
                    holdTail()
                    fadeIn=0;gapFrame=frame;gapFrames=0
                }
                gapFrames+=n-take
                let a=l.advanced(by:take), b=r.advanced(by:take)
                a.update(repeating:0,count:n-take);b.update(repeating:0,count:n-take)
                tail+=releaseStems(a,b,n-take)
            }
            for i in 0..<n {l[i]=tanh(l[i]);r[i]=tanh(r[i])}
            return silent && voicePeak==0 && tail==0
        }
        private func releaseStems(_ l:UnsafeMutablePointer<Float>,_ r:UnsafeMutablePointer<Float>,_ n:Int)->Int {
            let count=min(n,Self.fade-releaseCursor)
            for i in 0..<count {
                l[i]+=releaseL[releaseCursor+i]
                r[i]+=releaseR[releaseCursor+i]
            }
            releaseCursor+=count
            return count
        }
        private func mixSegment(_ l:UnsafeMutablePointer<Float>,_ r:UnsafeMutablePointer<Float>,_ n:Int)->Bool {
            l.update(repeating:0,count:n);r.update(repeating:0,count:n)
            var silent=true
            for i in slots.indices where slots[i].gain>0 {
                var a=slots[i]
                let clip=clips[a.clip],end=Double(clip.left.count-2)
                silent=false
                for j in 0..<n {
                    if a.pos>=end || a.gain<0.00004 {a.gain=0;break}
                    let p=Int(a.pos),f=Float(a.pos-Double(p))
                    let g=Float(a.gain*min(1,(end-a.pos)/17500,a.pos/42))
                    l[j]+=(clip.left[p]*(1-f)+clip.left[p+1]*f)*g
                    r[j]+=(clip.right[p]*(1-f)+clip.right[p+1]*f)*g
                    a.pos+=a.step
                    a.gain*=a.decay
                }
                slots[i]=a
            }
            return silent
        }
    }
    // Anchor the beginning of the rendered block to its host timestamp. A late
    // callback from a replaced score must never advance its successor.
    struct Position:Sendable {
        var ticket=0, start=0, count=0
        var host:UInt64=0
        var timed=false
        var piano:Float=0, voice:Float=0
        var gapFrame=0, gapFrames=0
        func presented(_ serial:Int, now:UInt64, latency:Double)->Int? {
            guard ticket==serial, ticket != 0 else {return nil}
            let seconds = now >= host ? AVAudioTime.seconds(forHostTime:now-host)
                                      : -AVAudioTime.seconds(forHostTime:host-now)
            // A valid output timestamp already denotes presentation of sample 0.
            // Apply device latency only to the callback-time fallback.
            let elapsed=seconds - (timed ? 0 : latency)
            let advance=Int((elapsed * Double(ScoreTimeline.rate)).rounded(.down))
            let raw=start+min(count,advance)
            // A future presentation timestamp may refer back into a previous
            // wait. Account for that silence once rather than rewinding music.
            return max(0,raw<gapFrame ? min(gapFrame,raw+gapFrames):raw)
        }
    }
    private let progress=OSAllocatedUnfairLock(initialState:Position())
    private let control=OSAllocatedUnfairLock(initialState:Mailbox())
    private let player:Player
    let name:String
    static let bundledName = "Yamaha C5 · 内置"
    static var bundledURL:URL? {Bundle.main.resourceURL?.appendingPathComponent("Salamander")}
    private static func portable(_ folder:URL?) -> Player? {
        guard let folder else {return nil}
        var clips=[Clip](),table=[[Int]]()
        for velocity in [6,9,12] {
            let base=clips.count
            for key in stride(from:36,through:84,by:3) {
                let url=folder.appendingPathComponent("\(key)-\(velocity).wav")
                guard let c=Clip(url,root:key), c.left.count==159000 else{return nil}
                clips.append(c)
            }
            // Keys are sampled at minor thirds. The nearest root is at
            // most a semitone away from any key in the playable range.
            table.append((36...84).map{base+($0-36+1)/3})
        }
        return Player(clips:clips,map:table)
    }
    static let installedName = "Logic Yamaha · 本机"
    static let libraryRoot=URL(fileURLWithPath:"/Library/Application Support",isDirectory:true)
    private static func installed(_ root:URL,logic:Bool) -> Player? {
        let path=logic ? "Logic/EXS Factory Samples/01 Acoustic Pianos/Yamaha Grand Piano" :
                         "GarageBand/Instrument Library/Sampler/Sampler Files/Grand Piano"
        let folder=root.appendingPathComponent(path,isDirectory:true)
        guard let files=try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) else{return nil}
        var clips=[Clip](), table=[[Int]]()
        for suffix in ["KM56_S.wav","_ped_mf.wav","KM56_H.wav"] {
            var ids=[Int]()
            let available=files.filter{$0.lastPathComponent.hasSuffix(suffix)}.sorted{$0.lastPathComponent<$1.lastPathComponent}
            for u in available {
                guard let key=Int(u.lastPathComponent.prefix(3)),(34...86).contains(key),
                      let clip=Clip(u,root:key) else{continue}
                ids.append(clips.count)
                clips.append(clip)
            }
            if ids.isEmpty {continue}
            let row=(36...84).map{ note in
                ids.min {abs(clips[$0].root-note)<abs(clips[$1].root-note)}!
            }
            if (36...84).allSatisfy({abs(clips[row[$0-36]].root-$0)<=4}) {table.append(row)}
        }
        guard !table.isEmpty, !logic || table.count==3 else{return nil}
        while table.count<3 {table.append(table.last!)}
        return Player(clips:clips,map:table)
    }
    init?(preferInstalled:Bool=true,bank:URL?=Grand.bundledURL,allowInstalled:Bool=true,root:URL=Grand.libraryRoot){
        if preferInstalled && allowInstalled,let p=Self.installed(root,logic:true) {
            player=p;name=Self.installedName;return
        }
        if let p=Self.portable(bank) {player=p;name=Self.bundledName;return}
        guard allowInstalled else{return nil}
        if !preferInstalled,let p=Self.installed(root,logic:true) {
            player=p;name=Self.installedName;return
        }
        guard let p=Self.installed(root,logic:false) else{return nil}
        player=p;name="GarageBand · 本机"
    }
    #if VERIFY_BANK
    /// Exercise the actual audio renderer without any system audio device.
    func testStrike(_ key:Int,velocity:Int,serial:Int) -> [Float] {
        var left=[Float](repeating:0,count:50000),right=left
        player.receive(Action(key:key,velocity:velocity,serial:serial))
        _=player.render(&left,&right,50000)
        player.receive(Action(key:nil,velocity:0,serial:-serial))
        var tail=[Float](repeating:0,count:57000),tailR=tail
        _=player.render(&tail,&tailR,57000)
        precondition(zip(left,right).contains{abs($0-$1)>0.0001})
        precondition(left.allSatisfy{$0.isFinite && abs($0)<1} && right.allSatisfy{$0.isFinite && abs($0)<1})
        return left
    }
    #endif
    private static func renderBlock(_ p:Player, _ control:OSAllocatedUnfairLock<Mailbox>,
                                    _ progress:OSAllocatedUnfairLock<Position>,
                                    _ left:UnsafeMutablePointer<Float>, _ right:UnsafeMutablePointer<Float>,
                                    _ count:Int, host:UInt64, timed:Bool)->Bool {
        _=control.withLockIfAvailable { p.receivePending(&$0) }
        let start=p.frame
        let gapFrame=p.gapFrame, gapFrames=p.gapFrames
        let silent=p.render(left,right,count)
        if p.ticket != 0 {
            let pos=Position(ticket:p.ticket,start:start,count:p.frame-start,host:host,timed:timed,
                             piano:p.pianoPeak,voice:p.voicePeak,gapFrame:gapFrame,gapFrames:gapFrames)
            _=progress.withLockIfAvailable { $0=pos }
        }
        return silent
    }
    func attach(to engine:AVAudioEngine){
        let fmt=AVAudioFormat(standardFormatWithSampleRate:44100,channels:2)!
        let p=player, c=control, progress=self.progress
        let node=AVAudioSourceNode(format:fmt) {silence,stamp,count,buffers in
            let out=UnsafeMutableAudioBufferListPointer(buffers)
            guard out.count==2,let a=out[0].mData,let b=out[1].mData else{return noErr}
            let time=stamp.pointee
            let timed=time.mFlags.contains(.hostTimeValid) && time.mHostTime != 0
            silence.pointee=ObjCBool(Grand.renderBlock(p,c,progress,
                a.assumingMemoryBound(to:Float.self),b.assumingMemoryBound(to:Float.self),Int(count),
                host:timed ? time.mHostTime : mach_absolute_time(),timed:timed))
            return noErr
        }
        engine.attach(node)
        engine.connect(node,to:engine.mainMixerNode,format:fmt)
    }
    // Independent of action serials. New dynamics never restart a score or a note.
    func setTouch(_ touch: PianoTouch) {
        control.withLock { $0.touch = touch }
    }
    func playScore(_ timeline:ScoreTimeline,vocal:[Float]=[],stream:VocalStream?=nil)->Int {
        control.withLock { box in
            let serial=box.next.serial+1
            box.send(Action(serial:serial,score:timeline.events,vocal:stream==nil ? vocal:[],stream:stream,end:timeline.end))
            return serial
        }
    }
    func scoreLevels(_ ticket:Int)->(piano:Float,voice:Float) {
        guard let pos=position(for:ticket) else{return (0,0)}
        return (pos.piano,pos.voice)
    }
    private func position(for ticket:Int)->Position? {
        guard ticket != 0, control.withLock({$0.next.serial==ticket && $0.next.score != nil}) else{return nil}
        let pos=progress.withLock{$0}
        return pos.ticket==ticket ? pos:nil
    }
    func presentedFrame(_ ticket:Int,latency:Double)->Int? {
        position(for:ticket)?.presented(ticket,now:mach_absolute_time(),latency:latency)
    }
    #if VERIFY_SCORE
    /// Offline only. Exercise the same command handoff, mix and meters as the device.
    func testDuetBlock(_ count:Int)->[Float] {
        var left=[Float](repeating:0,count:count), right=left
        let silent=Self.renderBlock(player,control,progress,&left,&right,count,host:mach_absolute_time(),timed:false)
        precondition(!silent || (left.allSatisfy{$0==0} && right.allSatisfy{$0==0}))
        var stereo=[Float]()
        stereo.reserveCapacity(count*2)
        for i in 0..<count {stereo.append(left[i]);stereo.append(right[i])}
        return stereo
    }
    func duetPreview(_ timeline:ScoreTimeline,vocal:[Float])->[Float] {
        _=playScore(timeline,vocal:vocal)
        var stereo=[Float]()
        stereo.reserveCapacity(timeline.end*2)
        for start in stride(from:0,to:timeline.end,by:1024) {
            stereo.append(contentsOf:testDuetBlock(min(1024,timeline.end-start)))
        }
        precondition(player.trace==timeline.events && player.frame==timeline.end)
        return stereo
    }
    func testScore(_ song:ScoreSong, blocks:[Int]=[1024], serial:Int=999,
                   output:((UnsafeBufferPointer<Float>,UnsafeBufferPointer<Float>)->Void)?=nil)->(Double,Double,Int) {
        let timeline=ScoreTimeline(song)
        player.receive(Action(key:nil,velocity:0,serial:serial,score:timeline.events))
        var l=[Float](repeating:0,count:blocks.max()!),r=l
        let total=timeline.end
        var energy=0.0,peak=0.0, count=0
        var block=0
        while count<total {
            let n=min(blocks[block % blocks.count],total-count)
            block+=1
            _=player.render(&l,&r,n)
            for i in 0..<n {let v=Double(l[i]);precondition(v.isFinite && abs(v)<=1);peak=max(peak,abs(v));energy+=v*v}
            if count < timeline.strikes[0].contact {
                let limit=min(n,timeline.strikes[0].contact-count)
                precondition(l.prefix(limit).allSatisfy{$0==0} && r.prefix(limit).allSatisfy{$0==0})
            }
            if let output {
                l.withUnsafeBufferPointer { left in
                    r.withUnsafeBufferPointer { right in
                        output(UnsafeBufferPointer(rebasing:left.prefix(n)),UnsafeBufferPointer(rebasing:right.prefix(n)))
                    }
                }
            }
            count+=n
        }
        precondition(player.trace==timeline.events && player.frame==total)
        return (sqrt(energy/Double(count)),peak,count)
    }
    #endif
    func play(_ note:Int?,_ velocity:Int){
        control.withLock{ box in
            box.send(Action(key:note,velocity:velocity,serial:box.next.serial+1))
        }
    }
}
