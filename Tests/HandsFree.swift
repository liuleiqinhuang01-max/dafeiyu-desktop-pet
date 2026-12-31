// Appended to an isolated copy of PetDesk by test-handsfree.sh.
// No device, service or Keychain access. One API transaction per wake.
import AVFAudio
private enum Fixture {
    final class Trigger:PetWake.Source {
        var emit:((PetWake.Event)->Void)?
        func authorize(_ done:@escaping(Result<Void,PetWake.Failure>)->Void){done(.success(()))}
        func listen(_ receive:@escaping(PetWake.Event)->Void)throws{emit=receive}
        func endRecognition(){emit=nil}
        func stop(){emit=nil}
    }
    final class Source:PetRecording.Source {
        var finish:(()->Void)?
        func permission(_ done:@escaping(Bool)->Void){done(true)}
        func listen(_ clip:PetRecording.Clip,end:@escaping()->Void)throws{
            precondition(trigger.emit==nil)
            let format=AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:3200)!
            buffer.frameLength=3200
            for n in 0..<3200 {buffer.floatChannelData![0][n]=n%2==0 ? 0.15 : -0.15}
            try clip.prepare(format)
            _=clip.receive(buffer)
            finish=end
        }
        func stop(){finish=nil}
    }
    final class Dictation:PetVoiceInput.Source {
        typealias Failure=PetVoiceInput.Failure
        var emit:((Result<String,Failure>,Bool)->Void)?
        func speechAccess(_ reply:@escaping(Bool)->Void){reply(true)}
        func microphoneAccess(_ reply:@escaping(Result<Void,Failure>)->Void){reply(.success(()))}
        func listen(_ receive:@escaping(Result<String,Failure>,Bool)->Void)throws{
            precondition(trigger.emit==nil && rec.finish==nil)
            emit=receive
        }
        func endAudio(){}
        func stop(){emit=nil}
    }
    static let trigger=Trigger(),rec=Source(),words=Dictation()
    static var spoken=0,calls=0
    static var messages=[String]()
    static var originalWindows=Set<ObjectIdentifier>()
    static func checkWindows(){
        precondition(NSApp.windows.allSatisfy{originalWindows.contains(ObjectIdentifier($0))},
                     "Voice interaction created an extra window")
    }
    static func show(_ message:String){
        checkWindows()
        messages.append(message)
    }
    static func hotword()->PetWake {
        PetWake(timing:.init(),center:NotificationCenter(),makeSource:{trigger})
    }
    static func capture()->PetRecording {
        PetRecording(limits:.init(waitForVoice:5),makeSource:{rec})
    }
    static func dictation()->PetVoiceInput {
        PetVoiceInput(limits:.init(),makeSource:{words})
    }
    static func remote(_ r:URLRequest)async throws ->Data {
        calls+=1
        precondition(r.value(forHTTPHeaderField:"Authorization")=="Bearer fixture")
        if calls==1 || calls==3 {
            precondition(r.url?.absoluteString=="https://api.deepseek.com/v1/tools/asr")
            precondition(r.value(forHTTPHeaderField:"Content-Type")?.hasPrefix("multipart/form-data")==true)
            return Data(#"{"text":"你在吗"}"#.utf8)
        }
        if calls==6 || calls==7 {
            precondition(r.url?.host=="api.kimi.com")
            let payload=try JSONSerialization.jsonObject(with:r.httpBody!) as! PetJSON
            let messages=payload["messages"] as! [[String:String]]
            if calls==6 {precondition(messages.count==2 && messages.last?["content"]=="今天辛苦啦")}
            else {
                precondition(messages.count==4 && messages[1]["content"]=="今天辛苦啦")
                let prior=try JSONSerialization.jsonObject(with:Data(messages[2]["content"]!.utf8)) as! PetJSON
                precondition(prior["text"] as? String=="在呀" && prior["action"] as? String=="chat")
                precondition(messages.last?["content"]=="你刚才说什么")
            }
            return try JSONSerialization.data(withJSONObject:["choices":[["finish_reason":"stop","message":["role":"assistant","content":#"{"version":1,"action":"chat","text":"在呀"}"#]]]])
        }
        let custom=calls==5
        precondition(calls==2 || calls==4 || custom)
        precondition(r.url?.absoluteString==(custom ? "https://other.invalid/prefix/v1/chat/completions":
                                                        "https://api.deepseek.com/chat/completions"))
        let payload=try JSONSerialization.jsonObject(with:r.httpBody!) as! PetJSON
        let messages=payload["messages"] as! [[String:String]]
        precondition(messages.last==["role":"user","content":custom ? "你好小鱼":"你在吗"])
        if custom {
            precondition(Set(payload.keys)==["model","messages","stream"])
            precondition(payload["model"] as? String=="custom-chat")
        }
        return try JSONSerialization.data(withJSONObject:["choices":[["finish_reason":"stop",
             "message":["role":"assistant","content":#"{"version":1,"action":"chat","text":"在呀"}"#]]]])
    }
    static func local(_ path:String,_ body:PetJSON?)async throws ->PetJSON{
        if path=="dialogue" {return ["ok":true,"system":"JSON","playback_id":""]}
        precondition(path=="reply" && body?["content"] as? String == #"{"version":1,"action":"chat","text":"在呀"}"#)
        spoken+=1
        return ["ok":true,"action":"chat","spoken":true,"text":"在呀"]
    }
}
extension PetDesk {
    private func wait(_ predicate:()->Bool){
        let deadline=Date().addingTimeInterval(5)
        while !predicate(){
            precondition(Date()<deadline,"timeout")
            RunLoop.main.run(until:Date().addingTimeInterval(0.01))
            Fixture.checkWindows()
        }
    }
    fileprivate func verifyKimi(_ prefs:UserDefaults) {
        let route=target!
        precondition(route.isKimi && !CloudSettings.contextAllowed(prefs,route))
        prefs.set(route.wakeIdentity,forKey:CloudSettings.contextConsentKey)
        prefs.set(route.wakeIdentity,forKey:wakeKey)
        restoreWake()
        wait{armed && Fixture.trigger.emit != nil}
        Fixture.trigger.emit?(.keyword("今天辛苦啦",false))
        Fixture.trigger.emit?(.keyword("今天辛苦啦",true))
        wait{!busy && Fixture.calls==6 && Fixture.spoken==4}
        wait{armed}
        Fixture.trigger.emit?(.keyword("你刚才说什么",true))
        wait{!busy && Fixture.calls==7 && Fixture.spoken==5}
        prefs.removeObject(forKey:CloudSettings.contextConsentKey)
        _=context(route)
        precondition(chatHistory.isEmpty)
        close(revoke:true)
        print("PASS Kimi explicit same-utterance wake,2-turn context opt-in, revocation wipes memory")
    }
    fileprivate func verify(_ prefs:UserDefaults,custom:Bool) {
        Fixture.checkWindows()
        restoreWake()
        precondition(!enabled && !listening && !wake.active && Fixture.trigger.emit==nil)
        prefs.set(target!.wakeIdentity,forKey:wakeKey)
        restoreWake()
        if custom {
            wait{armed && Fixture.trigger.emit != nil}
            Fixture.trigger.emit?(.hit)
            wait{Fixture.words.emit != nil}
            precondition(!armed && listening && !wake.active && Fixture.rec.finish==nil)
            let send=Fixture.words.emit!
            Fixture.messages.removeAll()
            send(.success("你好"),false)
            RunLoop.main.run(until:Date().addingTimeInterval(0.02))
            precondition(Fixture.calls==4 && Fixture.spoken==2)
            send(.success("你好小鱼"),true)
            send(.success("重复识别"),true)
            wait{!busy && Fixture.spoken==3}
            wait{armed}
            precondition(Fixture.messages.contains{$0.contains("在呀")})
            precondition(Fixture.calls==5 && Fixture.spoken==3 && Fixture.words.emit==nil)
            toggleWake()
            close()
            print("PASS custom API, on-device final transcript only, one chat POST, bubble reply, no new window")
            return
        }
        for n in 1...2 {
            wait{armed && Fixture.trigger.emit != nil}
            Fixture.messages.removeAll()
            let fire=Fixture.trigger.emit!
            fire(.hit);fire(.hit)
            wait{Fixture.rec.finish != nil}
            precondition(!armed && listening && !wake.active)
            Fixture.rec.finish?()
            wait{!busy && Fixture.spoken==n}
            precondition(Fixture.messages.contains{$0.contains("在呀")} && Fixture.calls==2*n)
        }
        wait{armed}
        Fixture.trigger.emit?(.hit)
        wait{Fixture.rec.finish != nil}
        let late=Fixture.rec.finish!
        toggleWake();late()
        wait{!busy}
        RunLoop.main.run(until:Date().addingTimeInterval(0.02))
        precondition(!enabled && !wake.active && Fixture.calls==4 && Fixture.spoken==2)
        close()
        print("PASS no implicit wake, 2 simulated DeepSeek wake → ASR → chat cycles with bubble replies, no new window, duplicate hits suppressed, disabled mid-capture")
    }
}
@main enum DeskTest {
    static func main()throws {
        _=NSApplication.shared
        guard NSScreen.main != nil else{throw CocoaError(.featureUnsupported)}
        Fixture.originalWindows=Set(NSApp.windows.map{ObjectIdentifier($0)})
        let domain="local.tide.test."+UUID().uuidString
        let prefs=UserDefaults(suiteName:domain)!
        defer{prefs.removePersistentDomain(forName:domain)}
        for custom in [false,true] {
            prefs.set(custom ? "https://other.invalid/prefix/v1":"https://api.deepseek.com",forKey:CloudSettings.endpointKey)
            prefs.set(custom ? "custom-chat":"deepseek-flash",forKey:CloudSettings.modelKey)
            let desk=PetDesk(PetLocalAPI(),defaults:prefs,blocked:{false},display:{text,_ in Fixture.show(text)})
            desk.verify(prefs,custom:custom)
            Fixture.checkWindows()
        }
        prefs.set("https://api.kimi.com/coding/v1",forKey:CloudSettings.endpointKey)
        prefs.set("k3.2-flash",forKey:CloudSettings.modelKey)
        let kimi=PetDesk(PetLocalAPI(),defaults:prefs,blocked:{false},display:{text,_ in Fixture.show(text)})
        kimi.verifyKimi(prefs)
    }
}
