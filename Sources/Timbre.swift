import Foundation
import AVFAudio

// Relative harmonic strengths averaged across voiced vowels. The profile has
// no time axis and contains neither a recording nor a sequence of notes.
struct Timbre: Codable {
    let envelope: [Double]
    let centerHz: Double
    let frames: Int
    static let settingsKey="user.envelope.v1"
    static let savedKey="user.saved.envelope.v1"
    static var saved: Timbre? {
        guard let d=UserDefaults.whale.data(forKey:savedKey),
              let t=try? JSONDecoder().decode(Timbre.self,from:d),t.envelope.count==51 else {return nil}
        return t
    }
    static var current:Timbre? {
        if let d=UserDefaults.whale.data(forKey:settingsKey),
           let t=try? JSONDecoder().decode(Timbre.self,from:d), t.envelope.count==51 {return t}
        let u=Bundle.main.url(forResource:"Voice",withExtension:"json") ?? URL(fileURLWithPath:"Assets/Voice.json")
        guard let data=try? Data(contentsOf:u),let t=try? JSONDecoder().decode(Timbre.self,from:data),t.envelope.count==51 else{return nil}
        return t
    }
    func amplitude(_ hz:Double)->Double {
        let p=max(0,min(49.999,hz/100))
        let i=Int(p),v=p-Double(i)
        return (envelope[i]*(1-v)+envelope[i+1]*v) * min(1.0,5000.0/max(1,hz))
    }
    struct NoVoice:LocalizedError {
        var errorDescription:String? { "没有找到足够的稳定人声。请选择一段 5 到 15 秒、背景清晰安静的独唱或说话录音。" }
    }
    static func learn(_ url:URL) throws -> Timbre {
        let audio=try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
        let format=audio.processingFormat, rate=format.sampleRate
        guard let buf=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:8192),format.channelCount>0 else {throw NoVoice()}
        let tracker=MelodyTracker()
        var energy=Array(repeating:0.0,count:51),weight=energy,pitch=[Double]()
        tracker.measure = { hz,powers,bin,total in
            guard hz>100,hz<950 else{return}
            pitch.append(hz)
            var k=1
            while k<=32 && hz*Double(k)<min(5320,rate/2-40) {
                let freq=hz*Double(k),idx=Int((freq/bin).rounded())
                guard idx>1,idx+2<powers.count else {break}
                let val=Double(powers[(idx-2)...(idx+2)].max() ?? 0)/total
                let magnitude=sqrt(max(0,min(1,val)))*pow(Double(k),0.82)
                let slot=Int((freq/100).rounded())
                for j in max(0,slot-4)...min(50,slot+4) {
                    let r=(Double(j*100)-freq)/(100+0.019*freq),q=exp(-0.5*r*r)
                    energy[j]+=q*magnitude
                    weight[j]+=q
                }
                k+=1
            }
        }
        var remaining=min(Int(audio.length),Int(rate*30))
        while remaining>0 {
            try audio.read(into:buf,frameCount:AVAudioFrameCount(min(remaining,8192)))
            let n=Int(buf.frameLength)
            guard n>0,let ch=buf.floatChannelData else {break}
            var mono=[Float](repeating:0,count:n)
            for j in 0..<Int(format.channelCount) {
                for i in 0..<n {mono[i]+=ch[j][i]/Float(format.channelCount)}
            }
            _=tracker.push(mono,sampleRate:rate)
            remaining-=n
        }
        guard pitch.count>=32 else {throw NoVoice()}
        let spectrum=zip(energy,weight).map{f,w in max(0.02,f/max(1,w))}
        let high=spectrum.max() ?? 1
        return Timbre(envelope:spectrum.map{$0/high},centerHz:pitch.sorted()[pitch.count/2],frames:pitch.count)
    }
}

extension UserDefaults {
    #if LOCAL_YU01
    static let whale=UserDefaults(suiteName:"local.tide.whalepiano.desktop.yu01preview")!
    #else
    static let whale=UserDefaults.standard
    #endif
}
