import AVFAudio
import Foundation
import Darwin
import CryptoKit

// Fixed per-user runtime. No discovery through working directories, old
// machine pointers or arbitrary ancestor paths. No I/O writes on root/status.
enum PetLocal {
    private static let fm=FileManager.default
    private static let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "6.7"
    static var support:URL? {
        fm.urls(for:.applicationSupportDirectory,in:.userDomainMask).first?
            .appendingPathComponent("Dafeiyu/Runtime-"+version,isDirectory:true)
    }
    private static var explicitLocal:URL? {
        guard let path=Bundle.main.object(forInfoDictionaryKey:"DafeiyuLocalVoiceRoot") as? String,path.hasPrefix("/") else{return nil}
        return URL(fileURLWithPath:path,isDirectory:true)
    }
    private static func valid(_ url:URL)->Bool {
        fm.isReadableFile(atPath:url.appendingPathComponent("Installer/model-manifest.json").path) &&
        fm.isReadableFile(atPath:url.appendingPathComponent("DafeiyuMCP/pet_api.py").path)
    }
    static var root:URL? {
        if let explicitLocal,valid(explicitLocal){return explicitLocal}
        guard let support,valid(support),fm.isReadableFile(atPath:support.appendingPathComponent("runtime-files.json").path) else{return nil}
        return support
    }
    static var template:URL? {Bundle.main.resourceURL?.appendingPathComponent("RuntimeTemplate",isDirectory:true)}
    struct Entry:Decodable {let path,sha256:String;let size:Int;let executable:Bool}
    struct Template:Decodable {let schema:Int;let version:String;let files:[Entry]}
    static func prepareRuntime(from source:URL,to dest:URL,version expected:String)throws->URL {
        let marker=source.appendingPathComponent("runtime-files.json")
        let manifest=try JSONDecoder().decode(Template.self,from:Data(contentsOf:marker))
        guard manifest.schema==1,manifest.version==expected,!manifest.files.isEmpty,manifest.files.count<=50 else{throw CocoaError(.fileReadCorruptFile)}
        let paths=manifest.files.map(\.path)
        guard Set(paths).count==paths.count,
              paths.contains("Installer/安装歌声能力.command"),paths.contains("DafeiyuMCP/pet_api.py"),
              paths.contains("DafeiyuMCP/构建/dafeiyu-mcp") else{throw CocoaError(.fileReadCorruptFile)}
        // Check source digests before writing anything. Bundle is local code-only.
        var verified=[(Entry,Data)]()
        for entry in manifest.files {
            let parts=entry.path.split(separator:"/")
            guard !entry.path.hasPrefix("/"),!parts.contains(".."),!parts.contains("."),
                  entry.size>0,entry.size<=16*1024*1024,
                  ["Installer","Fishy","DafeiyuMCP","Tune","Mac","VERSION","LICENSE","THIRD_PARTY_NOTICES.md"].contains(String(parts.first ?? "")),
                  !entry.path.contains("/models/"),!entry.path.contains("/.venv/"),!entry.path.contains("/hum-bank/") else{throw CocoaError(.fileReadCorruptFile)}
            let url=source.appendingPathComponent(entry.path)
            guard url.resolvingSymlinksInPath().path==source.resolvingSymlinksInPath().appendingPathComponent(entry.path).path,
                  let data=try? Data(contentsOf:url),data.count==entry.size,
                  SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined()==entry.sha256 else{throw CocoaError(.fileReadCorruptFile)}
            verified.append((entry,data))
        }
        try fm.createDirectory(at:dest,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:dest.path)
        guard dest.resolvingSymlinksInPath().path==dest.standardizedFileURL.path else{throw CocoaError(.fileReadNoPermission)}
        for (entry,data) in verified {
            let path=dest.appendingPathComponent(entry.path)
            guard path.resolvingSymlinksInPath().path==path.standardizedFileURL.path else{throw CocoaError(.fileReadNoPermission)}
            if fm.fileExists(atPath:path.path) {
                guard (try? Data(contentsOf:path))==data else{throw CocoaError(.fileWriteFileExists)}
            } else {
                try fm.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                try data.write(to:path,options:.atomic)
            }
            try fm.setAttributes([.posixPermissions:entry.executable ? 0o700:0o600],ofItemAtPath:path.path)
        }
        let local=dest.appendingPathComponent("runtime-files.json")
        guard local.resolvingSymlinksInPath().path==local.standardizedFileURL.path else{throw CocoaError(.fileReadNoPermission)}
        try Data(contentsOf:marker).write(to:local,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:local.path)
        return dest
    }
    static func prepareRuntime()throws->URL {
        if let explicitLocal,valid(explicitLocal){return explicitLocal}
        guard let template,let support else{throw CocoaError(.fileNoSuchFile)}
        return try prepareRuntime(from:template,to:support,version:version)
    }
    static var canPrepare:Bool {
        root != nil || (template.map{fm.isReadableFile(atPath:$0.appendingPathComponent("runtime-files.json").path)} ?? false)
    }
    static func speechInstalled(_ voice:String,at root:URL?=PetLocal.root)->Bool {
        guard let root,["yuyujiang","yuyujie"].contains(voice),
              fm.isExecutableFile(atPath:root.appendingPathComponent("Fishy/say").path),
              fm.isExecutableFile(atPath:root.appendingPathComponent("Fishy/.venv/bin/python").path),
              let data=try? Data(contentsOf:root.appendingPathComponent("Installer/model-manifest.json")),
              let j=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let files=(j["fishy"] as? [String:[[String:Any]]])?[voice],files.count==7 else{return false}
        if explicitLocal==nil {
            guard let stamp=try? Data(contentsOf:root.appendingPathComponent("speech-verified.json")),
                  let marker=try? JSONSerialization.jsonObject(with:stamp) as? [String:Any],
                  marker["schema"] as? Int==1,(marker["voices"] as? [String:Bool])?[voice]==true else{return false}
        }
        return files.allSatisfy{item in
            guard let path=item["path"] as? String,let size=item["size"] as? Int,
                  path.hasPrefix("Fishy/models/dsh-vits-"+voice+"-v2/"),!path.contains(".."),
                  let attr=try? fm.attributesOfItem(atPath:root.appendingPathComponent(path).path) else{return false}
            return (attr[.size] as? NSNumber)?.intValue==size
        }
    }
    static func hummingInstalled(_ voice:String,at root:URL?=PetLocal.root)->Bool {
        guard let root,["yuyujiang","yuyujie"].contains(voice) else{return false}
        // Actual independent decoder check: all six samples must be 48k mono.
        return [55,59,63,67,71,75].allSatisfy{note in
            guard let f=try? AVAudioFile(forReading:root.appendingPathComponent("Fishy/hum-bank/ah-"+voice+"-"+String(note)+".wav")) else{return false}
            return f.length>256 && f.processingFormat.sampleRate==48000 && f.processingFormat.channelCount==1
        }
    }
    static let experimentalGuideVersion="fishy-v2-psola-energy-gate-r1"
    static let experimentalSingingEngine="seed-vc-svc-v1-50-score-anchor-51383ef-portable-guide-v2-r1"
    private static func sha256(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
    static func singingInstalled(_ voice:String,at root:URL?=PetLocal.root)->Bool {
        guard let root,speechInstalled(voice,at:root),
              fm.isExecutableFile(atPath:root.appendingPathComponent("work/SeedVCTrial/.venv/bin/python").path),
              let manifestData=try? Data(contentsOf:root.appendingPathComponent("Installer/model-manifest.json")),
              let manifest=try? JSONSerialization.jsonObject(with:manifestData) as? [String:Any],
              let guide=manifest["portable_guide"] as? [String:Any],
              guide["path"] as? String=="DafeiyuMCP/Voice/portable_guide.py",
              guide["version"] as? String==experimentalGuideVersion,
              guide["engine"] as? String==experimentalSingingEngine,
              guide["experimental"] as? Bool==true,
              let digest=guide["sha256"] as? String,
              let guideData=try? Data(contentsOf:root.appendingPathComponent("DafeiyuMCP/Voice/portable_guide.py")),
              sha256(guideData)==digest,
              let inference=try? Data(contentsOf:root.appendingPathComponent("work/SeedVCTrial/seed-vc/inference.py")),
              sha256(inference)==manifest["seed_inference_sha256"] as? String,
              let stamp=try? Data(contentsOf:root.appendingPathComponent("singing-verified.json")),
              let marker=try? JSONSerialization.jsonObject(with:stamp) as? [String:Any],
              marker["schema"] as? Int==1,marker["experimental"] as? Bool==true,
              marker["engine"] as? String==experimentalSingingEngine,
              marker["guide_version"] as? String==experimentalGuideVersion,
              marker["manifest_sha256"] as? String==sha256(manifestData),
              marker["guide_sha256"] as? String==digest,
              (marker["voices"] as? [String:Bool])?[voice]==true,
              let seedFiles=manifest["seed_models"] as? [[String:Any]],seedFiles.count==9 else{return false}
        // Installer verified complete hashes already; lightweight UI gate also
        // ensures every model remains present with its exact byte size.
        // A Hugging Face snapshot may link into its own local blobs; never
        // resolve model files outside this selected runtime's checkpoints.
        let allowed=root.resolvingSymlinksInPath().appendingPathComponent("work/SeedVCTrial/seed-vc/checkpoints").path+"/"
        return seedFiles.allSatisfy{item in
            guard let path=item["path"] as? String,let size=item["size"] as? Int,
                  path.hasPrefix("work/SeedVCTrial/seed-vc/checkpoints/"),!path.contains("..") else{return false}
            let url=root.appendingPathComponent(path).resolvingSymlinksInPath()
            guard url.path.hasPrefix(allowed),let attr=try? fm.attributesOfItem(atPath:url.path) else{return false}
            return (attr[.size] as? NSNumber)?.intValue==size
        }
    }
    static func portableGuideSupports(_ plan:[String:Any])->Bool {
        let rate=44100 // fixed portable singing sample clock
        guard plan["rate"] as? Int==rate,let end=plan["end"] as? Int,
              (rate/2...rate*120).contains(end),
              let words=plan["syllables"] as? [[String:Any]],(1...256).contains(words.count),
              let counter=plan["counter"] as? [[String:Any]],counter.isEmpty else{return false}
        var previous=0
        for word in words {
            guard let lyric=word["lyric"] as? String,(1...8).contains(lyric.unicodeScalars.count),
                  let notes=word["notes"] as? [[String:Int]],(1...32).contains(notes.count) else{return false}
            for note in notes {
                guard let on=note["on"],let off=note["off"],let midi=note["midi"],
                      previous<=on,on<off,off<=end,(48...79).contains(midi),off-on>=Int(ceil(Double(rate)*0.07)) else{return false}
                previous=off
            }
        }
        return true
    }
    static let environment=["HOME":NSHomeDirectory(),"TMPDIR":NSTemporaryDirectory(),
        "PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LANG":"en_US.UTF-8","PYTHONUTF8":"1"]
}

// Runs a short local helper with a single bounded request. The control queue
// never waits for audio generation or reads from a pipe.
final class PetHelper {
    private let process=Process()
    private var done:((Data?)->Void)?
    func run(_ executable:URL,_ arguments:[String],input:Data,limit:Int,timeout:Double,
             completion:@escaping(Data?)->Void) throws {
        let request=Pipe(),response=Pipe()
        let writer=request.fileHandleForWriting,reader=response.fileHandleForReading
        guard fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)==0 else{throw CocoaError(.fileWriteUnknown)}
        process.executableURL=executable
        process.arguments=arguments
        process.standardInput=request
        process.standardOutput=response
        process.standardError=FileHandle.nullDevice
        process.environment=PetLocal.environment
        try process.run()
        done=completion
        DispatchQueue.main.asyncAfter(deadline:.now()+timeout) { [weak self] in
            guard let self,let report=self.done else{return}
            self.cancel()
            report(nil)
        }
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            var result:Data?
            do {
                try writer.write(contentsOf:input)
                try writer.close()
                var data=Data()
                while let chunk=try reader.read(upToCount:65536),!chunk.isEmpty {
                    data.append(chunk)
                    guard data.count<=limit else{throw CocoaError(.fileReadTooLarge)}
                }
                process.waitUntilExit()
                if process.terminationStatus==0 { result=data }
            } catch {
                try? writer.close()
                if process.isRunning { process.terminate() }
            }
            try? reader.close()
            let delivered=result
            DispatchQueue.main.async { [self] in
                let report=done
                done=nil
                report?(delivered)
            }
        }
    }
    func cancel(){
        done=nil
        if process.isRunning {process.terminate()}
    }
}

final class PetSpeech:NSObject,AVAudioPlayerDelegate {
    static func installed(_ voice:String)->Bool {PetLocal.speechInstalled(voice)}
    private let helper=PetHelper()
    private var player:AVAudioPlayer?
    private var finish:((Bool)->Void)?
    let id:String,voice:String
    init(_ id:String,_ voice:String){self.id=id;self.voice=voice}
    var speaking:Bool {player != nil}
    var elapsedMS:Int {Int((player?.currentTime ?? 0)*1000)}
    var durationMS:Int {Int((player?.duration ?? 0)*1000)}
    private(set) var mouth=0.0
    func sample(){
        guard let player,player.isPlaying else{mouth=0;return}
        player.updateMeters()
        let level=min(1.0,max(0.0,(Double(player.averagePower(forChannel:0))+52)/38))
        mouth += (level-mouth)*(level>mouth ? 0.8:0.53)
    }
    func start(_ text:String,playing:@escaping()->Void,finished:@escaping(Bool)->Void)throws {
        guard let file=PetLocal.root?.appendingPathComponent("Fishy/say") else{throw CocoaError(.fileNoSuchFile)}
        finish=finished
        try helper.run(file,[voice,"--conversation"],input:Data(text.utf8),limit:4_000_000,timeout:30) { [weak self] data in
            guard let self else{return}
            guard let data,let audio=try? AVAudioPlayer(data:data),audio.duration>0,audio.duration<=90.1 else {
                self.complete(false);return
            }
            self.player=audio
            audio.delegate=self
            audio.isMeteringEnabled=true
            guard audio.prepareToPlay(),audio.play() else {self.complete(false);return}
            playing()
            DispatchQueue.main.asyncAfter(deadline:.now()+audio.duration+2) { [weak self] in self?.complete(false) }
        }
    }
    func stop(){
        helper.cancel()
        player?.delegate=nil
        player?.stop()
        player=nil
        finish=nil
        mouth=0
    }
    private func complete(_ success:Bool){
        let callback=finish
        stop()
        callback?(success)
    }
    func audioPlayerDidFinishPlaying(_ player:AVAudioPlayer,successfully flag:Bool){
        if player===self.player {complete(flag)}
    }
    func audioPlayerDecodeErrorDidOccur(_ player:AVAudioPlayer,error:Error?) {
        if player===self.player {complete(false)}
    }
}
