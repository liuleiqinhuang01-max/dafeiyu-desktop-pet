import Foundation
import AVFAudio

enum HumStyle: String, CaseIterable {
    case soft, light, classic, yu01, yuyujiang, yuyujie
    static let key = "fishyVoice"
    static let allCases:[HumStyle] = [.yuyujiang,.yuyujie]
    static var current: HumStyle {
        UserDefaults.whale.string(forKey:key)=="yuyujie" ? .yuyujie:.yuyujiang
    }
    var title: String {
        switch self {
        case .yuyujiang:return "鱼鱼酱"
        case .yuyujie:return "鱼鱼姐"
        case .yu01: return "yu01 · 轻哼"
        case .soft: return "软萌 · 闭口嗯"
        case .light: return "清亮 · 轻声啊"
        case .classic: return "原版 · 5.1"
        }
    }
    var prefix: String { self == .classic ? "ah-" : "ah-\(rawValue)-" }
}

/// Local looped vowels from pre-rendered, non-musical character speech.
/// Audio sample positions are advanced only by the engine's render callback.
final class VowelBank {
    private var waves=[[Float]]()
    private var rates=[Double]()
    private var current=0, prior=0
    private var frame=0.0, lastFrame=0.0, blend=1.0
    private var pitch=0.0
    func restart() {
        frame=0;lastFrame=0;blend=1;pitch=0
    }
    init?(style: HumStyle = .current){
        guard [.yuyujiang,.yuyujie].contains(style),let root=PetLocal.root?.path else{return nil}
        for note in [55,59,63,67,71,75] {
            let name=style.prefix+String(note)
            let u=URL(fileURLWithPath:root).appendingPathComponent("Fishy/hum-bank/"+name+".wav")
            guard let sound=try? AVAudioFile(forReading:u),sound.length>256,
                  sound.processingFormat.sampleRate==48000, sound.processingFormat.channelCount==1,
                  let buf=AVAudioPCMBuffer(pcmFormat:sound.processingFormat,frameCapacity:AVAudioFrameCount(sound.length)),
                  (try? sound.read(into:buf)) != nil,buf.frameLength==sound.length,
                  let data=buf.floatChannelData?[0] else {return nil}
            waves.append(Array(UnsafeBufferPointer(start:data,count:Int(buf.frameLength))))
            rates.append(440*exp2(Double(note-69)/12))
        }
    }
    func select(_ hz:Double){
        if hz<=0 || hz==pitch {return}
        let n=69+12*log2(hz/440)
        let id=max(0,min(5,Int(((n-55)/4).rounded())))
        if current != id {
            prior=current;current=id;lastFrame=frame;frame=0
            blend=pitch==0 ? 1:0
        }
        pitch=hz
    }
    private func read(_ position:Double,_ id:Int)->Double {
        let i=Int(position),count=waves[id].count
        let frac=position-Double(i)
        return Double(waves[id][i])*(1-frac)+Double(waves[id][i+1<count ? i+1:0])*frac
    }
    func sample(_ hz:Double)->Double {
        var v=read(frame,current)
        frame+=hz/rates[current]
        if frame>=Double(waves[current].count){frame-=Double(waves[current].count)}
        if blend<1 {
            let old=read(lastFrame,prior)
            lastFrame+=hz/rates[prior]
            if lastFrame>=Double(waves[prior].count){lastFrame-=Double(waves[prior].count)}
            v=old*(1-blend)+v*blend
            blend=min(1,blend+1/1280.0)
        }
        return v
    }
}
