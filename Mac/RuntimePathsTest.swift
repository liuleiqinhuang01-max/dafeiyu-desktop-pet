import Foundation
import CryptoKit
@main enum RuntimePathsTest {
    static func main() throws {
        let args=CommandLine.arguments
        let source=URL(fileURLWithPath:args[1]).resolvingSymlinksInPath()
        let dest=URL(fileURLWithPath:args[2]).resolvingSymlinksInPath()
        let root=try PetLocal.prepareRuntime(from:source,to:dest,version:"6.7")
        precondition(root==dest)
        for v in ["yuyujiang","yuyujie"] {
            precondition(!PetLocal.speechInstalled(v,at:root))
            precondition(!PetLocal.hummingInstalled(v,at:root))
            precondition(!PetLocal.singingInstalled(v,at:root))
        }
        // Synthetic verified-runtime gate. No actual weights/voices or
        // running interpreter; verify smaller metadata and exact file sizes.
        let experimental=dest.deletingLastPathComponent().appendingPathComponent("experimental-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:experimental)}
        func write(_ rel:String,_ data:Data,exec:Bool=false)throws {
            let p=experimental.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at:p.deletingLastPathComponent(),withIntermediateDirectories:true)
            try data.write(to:p)
            if exec {try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:p.path)}
        }
        func hash(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
        var fishy=[String:[[String:Any]]]()
        let dummy=Data("fixture".utf8)
        for v in ["yuyujiang","yuyujie"] {
            var entries=[[String:Any]]()
            for i in 0..<7 {
                let rel="Fishy/models/dsh-vits-"+v+"-v2/m"+String(i)
                try write(rel,dummy)
                entries.append(["path":rel,"size":dummy.count])
            }
            fishy[v]=entries
        }
        for rel in ["Fishy/say","Fishy/.venv/bin/python","work/SeedVCTrial/.venv/bin/python"] {try write(rel,dummy,exec:true)}
        var models=[[String:Any]]()
        for i in 0..<9 {
            let rel="work/SeedVCTrial/seed-vc/checkpoints/model"+String(i)
            try write(rel,dummy);models.append(["path":rel,"size":dummy.count])
        }
        let guidePath="DafeiyuMCP/Voice/portable_guide.py"
        try write(guidePath,dummy);try write("work/SeedVCTrial/seed-vc/inference.py",dummy)
        let guideSHA=hash(dummy)
        let manifest:[String:Any]=["fishy":fishy,"seed_models":models,"seed_inference_sha256":hash(dummy),
            "portable_guide":["path":guidePath,"version":PetLocal.experimentalGuideVersion,"engine":PetLocal.experimentalSingingEngine,
                              "experimental":true,"sha256":guideSHA]]
        let manifestData=try JSONSerialization.data(withJSONObject:manifest)
        try write("Installer/model-manifest.json",manifestData)
        try write("speech-verified.json",try JSONSerialization.data(withJSONObject:["schema":1,"voices":["yuyujiang":true,"yuyujie":true]]))
        precondition(!PetLocal.singingInstalled("yuyujiang",at:experimental))
        let stamp:[String:Any]=["schema":1,"experimental":true,"guide_version":PetLocal.experimentalGuideVersion,
                                "engine":PetLocal.experimentalSingingEngine,"manifest_sha256":hash(manifestData),"guide_sha256":guideSHA,
                                "voices":["yuyujiang":true,"yuyujie":false]]
        try write("singing-verified.json",try JSONSerialization.data(withJSONObject:stamp))
        precondition(PetLocal.singingInstalled("yuyujiang",at:experimental))
        precondition(!PetLocal.singingInstalled("yuyujie",at:experimental))
        try write(guidePath,Data("changed".utf8))
        precondition(!PetLocal.singingInstalled("yuyujiang",at:experimental))
        let short:[String:Any]=["rate":44100,"end":44100,"syllables":[["lyric":"青","notes":[["on":1000,"off":8000,"midi":64]]]],"counter":[[String:Any]]()]
        precondition(PetLocal.portableGuideSupports(short))
        var long=short;long["end"]=44100*121;precondition(!PetLocal.portableGuideSupports(long))
        var counter=short;counter["counter"]=[["fixture":1]];precondition(!PetLocal.portableGuideSupports(counter))
        print("PASS experimental marker voice scope, SHA mismatch, no legacy dependency and V2 score gate")
        _=try PetLocal.prepareRuntime(from:source,to:dest,version:"6.7")
        let helper=dest.appendingPathComponent("Fishy/synth.py")
        try Data("fixture local change".utf8).write(to:helper)
        do {_=try PetLocal.prepareRuntime(from:source,to:dest,version:"6.7");fatalError("modified helper overwritten")} catch {}
        let preserved=try String(contentsOf:helper,encoding:.utf8)
        precondition(preserved=="fixture local change")
        print("PASS Swift runtime materialization, exact source SHA, idempotency, no-model capabilities false, changed helper preserved")
    }
}
