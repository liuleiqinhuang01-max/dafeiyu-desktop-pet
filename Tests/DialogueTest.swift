// Only synthetic audio, a fake key and injected API responses. Optional
// --live checks the local app through its private Unix socket with audio output.
import Foundation
import AVFAudio

@main enum DialogueTest {
    typealias JSON = PetDialogue.JSON
    static func encode(_ object:JSON)throws->Data {try JSONSerialization.data(withJSONObject:object)}
    static func body(_ content:String,reason:String="stop") throws->Data {
        try encode(["choices":[["finish_reason":reason,"message":["role":"assistant","content":content]]]])
    }
    static func sample()throws ->Data {
        let clip=PetRecording.Clip(waitForVoice:5)
        let format=AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
        let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:3200)!
        buffer.frameLength=3200
        for n in 0..<3200 {buffer.floatChannelData![0][n]=n%2==0 ? 0.14 : -0.14}
        try clip.prepare(format)
        _=clip.receive(buffer)
        return try clip.wav()
    }

    static func compatible(_ wav:Data,chat:String) async throws {
        let base="https://other.invalid:8443/gateway/v1"
        let text=try CloudSettings.Target(endpoint:base+"/",model:"custom/model")
        let audio=try CloudSettings.Target(endpoint:base+"/",model:"custom/model",transcriptionModel:"voice-1")
        let response=try body(chat)
        var requests=[String](),submits=0
        let key:(CloudSettings.Target)throws->String={ target in
            precondition(target.account==text.account)
            return "fixture-compatible"
        }
        let local:PetDialogue.Local={path,data in
            if path=="dialogue" {return ["ok":true,"system":"JSON","playback_id":"local-only"]}
            precondition(path=="reply" && data?["content"] as? String==chat)
            precondition(data?["expected_playback_id"] as? String=="local-only" && data?["user_text"] as? String=="你在吗" && data?.count==4)
            submits+=1
            return ["ok":true,"action":"chat","spoken":true]
        }
        let remote:PetDialogue.Remote={ request in
            precondition(request.httpMethod=="POST")
            precondition(request.value(forHTTPHeaderField:"Authorization")=="Bearer fixture-compatible")
            let url=request.url!.absoluteString
            requests.append(url)
            let raw=request.httpBody!
            if url==base+"/audio/transcriptions" {
                precondition(request.value(forHTTPHeaderField:"Content-Type")!.hasPrefix("multipart/form-data; boundary="))
                precondition(raw.range(of:wav) != nil)
                for marker in ["name=\"file\"","name=\"model\"","\r\n\r\nvoice-1\r\n"] {
                    precondition(raw.range(of:Data(marker.utf8)) != nil)
                }
                return try encode(["text":"你在吗"])
            }
            precondition(url==base+"/chat/completions")
            let payload=try JSONSerialization.jsonObject(with:raw) as! JSON
            precondition(Set(payload.keys)==["messages","model","stream"])
            precondition(payload["model"] as? String=="custom/model" && payload["stream"] as? Bool==false)
            let messages=payload["messages"] as! [[String:String]]
            precondition(messages==[["role":"system","content":"JSON"],["role":"user","content":"你在吗"]])
            return response
        }
        do {
            _=try await PetDialogue.run(.wav(wav),target:text,key:key,local:local,remote:remote){_ in}
            fatalError("raw audio accepted without a transcription model")
        } catch {}
        precondition(requests.isEmpty && submits==0)
        _=try await PetDialogue.run(.text("你在吗"),target:text,key:key,local:local,remote:remote){_ in}
        precondition(requests==[base+"/chat/completions"] && submits==1)
        requests.removeAll()
        var transcript=""
        _=try await PetDialogue.run(.wav(wav),target:audio,key:key,local:local,remote:remote){
            if case .transcript(let words)=$0 {transcript=words}
        }
        precondition(requests==[base+"/audio/transcriptions",base+"/chat/completions"])
        precondition(transcript=="你在吗" && submits==2)
        print("PASS custom text-only default, minimal chat JSON, optional same-origin multipart transcription and one local action per reply")
        let localScore = #"{"version":3,"bpm":96,"ppq":24,"length_ticks":24,"notes":[{"at":0,"ticks":24,"midi":60}]}"#
        var localScoreReceived=false
        _=try await PetDialogue.run(.text(localScore),target:text,key:{_ in fatalError("private score requested credentials")},local:{path,data in
            if path=="dialogue" {return ["ok":true,"system":"JSON","playback_id":""]}
            precondition(path=="reply" && data?["user_text"] as? String==localScore)
            let obj=try JSONSerialization.jsonObject(with:Data((data?["content"] as! String).utf8)) as! JSON
            precondition(obj["action"] as? String=="score" && (obj["score"] as? JSON)?["version"] as? Int==3)
            localScoreReceived=true
            return ["ok":true,"action":"score"]
        },remote:{_ in fatalError("private score sent to remote")}){_ in}
        precondition(localScoreReceived)
        print("PASS exact private structured score stays local; no key or remote call")


        let unauthorized=PetDialogue.failure(401).localizedDescription
        let forbidden=PetDialogue.failure(403).localizedDescription
        precondition(unauthorized.contains("401") && forbidden.contains("403"))
        precondition(unauthorized.replacingOccurrences(of:"401",with:"") != forbidden.replacingOccurrences(of:"403",with:""))
        for (input,stage,code) in [(PetDialogue.Input.wav(wav),"语音识别",401),(.text("你在吗"),"对话",403)] {
            var attempts=0
            do {
                _=try await PetDialogue.run(input,target:audio,key:key,local:local,remote:{ _ in
                    attempts+=1
                    throw PetDialogue.failure(code)
                }){_ in}
                fatalError("authentication failure accepted")
            } catch {
                let detail=error.localizedDescription
                precondition(detail.contains(stage) && detail.contains(String(code)) && !detail.contains("fixture-compatible"))
            }
            precondition(attempts==1 && submits==2)
        }
        print("PASS stage-specific 401/403 errors, no retries or local actions on failure")
    }

    static func catalog() async throws {
        let target=try CloudSettings.Target(endpoint:"https://api.kimi.com/coding/v1",model:"k3.2-flash")
        let lookup=#"{"version":1,"action":"lookup","query":"Test Waltz"}"#
        let title="Test Waltz"
        let input="帮我找 Test Waltz 的乐谱"
        let response=try body(lookup)
        var modelCalls=0,catalogCalls=0,replies=0
        let local:PetDialogue.Local={path,data in
            if path=="dialogue" {return ["ok":true,"system":"JSON","playback_id":"fixture"]}
            precondition(path=="reply")
            let obj=try JSONSerialization.jsonObject(with:Data((data?["content"] as! String).utf8)) as! JSON
            precondition(data?["user_text"] as? String==input)
            replies+=1
            if obj["action"] as? String=="lookup" {
                return ["ok":true,"action":"lookup","query":title,"metadata_only":true]
            }
            precondition(obj["action"] as? String=="chat" && obj["score"]==nil)
            precondition((obj["text"] as? String)?.contains("1890") == true)
            return ["ok":true,"action":"chat","text":obj["text"]!,"spoken":true]
        }
        let model:PetDialogue.Remote={req in
            modelCalls+=1
            precondition(req.httpMethod=="POST" && req.url?.host=="api.kimi.com")
            precondition(req.value(forHTTPHeaderField:"Authorization")=="Bearer fixture-kimi")
            return response
        }
        let catalog:PetDialogue.Remote={req in
            catalogCalls+=1
            let parts=URLComponents(url:req.url!,resolvingAgainstBaseURL:false)!
            precondition(req.httpMethod=="GET" && parts.host=="archive.org" && parts.path=="/advancedsearch.php")
            precondition(req.value(forHTTPHeaderField:"Authorization")==nil && req.httpBody==nil)
            let items=parts.queryItems!
            let q=items.first(where:{$0.name=="q"})!.value!
            precondition(q.hasPrefix("title:\""+title+"\" AND mediatype:texts") && q.contains("subject:\"Sheet music\"") && q.contains("year:[1000 TO"))
            precondition(Set(items.filter{$0.name=="fl[]"}.compactMap{$0.value})==["title","year","identifier","mediatype"])
            precondition(items.first(where:{$0.name=="rows"})?.value=="5")
            return try encode(["response":["docs":[
                ["title":title,"year":1890,"identifier":"fixture1","mediatype":"texts","notes":"discard"],
                ["title":title,"year":"2026","identifier":"modern","mediatype":"texts"],
                ["title":title,"year":"1891-1899","identifier":"unknown","mediatype":"texts"],
                ["title":title,"year":"1892","identifier":"https://bad.invalid/item/redirection","mediatype":"texts"],
                ["title":title,"year":"1893","identifier":"audio","mediatype":"audio"],
            ]]])
        }
        let result=try await PetDialogue.run(.text(input),target:target,key:{_ in "fixture-kimi"},local:local,remote:model,catalogRemote:catalog){_ in}
        precondition(modelCalls==1 && catalogCalls==1 && replies==2)
        let rows=result["score_lookup"] as! [JSON]
        precondition(rows.count==1 && rows[0]["year"] as? Int==1890 &&
                     rows[0]["catalog_url"] as? String=="https://archive.org/details/fixture1" &&
                     rows[0]["edition_verified"] as? Bool==false && rows[0]["notes"]==nil)
        print("PASS current Kimi-compatible request → validated metadata intent → one unauthenticated catalog query → chat only; modern/malformed/unrelated sources rejected")
        do {
            _=try await PetDialogue.run(.text(input),target:target,key:{_ in "fixture-kimi"},local:{path,_ in
                if path=="dialogue" {return ["ok":true,"system":"JSON","playback_id":"fixture"]}
                return ["ok":true,"action":"lookup","query":"Unrelated private information","metadata_only":true]
            },remote:model,catalogRemote:{_ in fatalError("unverified query reached external catalog")}){_ in}
            fatalError("unverified query accepted")
        } catch {}
        let failure=try await PetDialogue.run(.text(input),target:target,key:{_ in "fixture-kimi"},local:{path,data in
            if path=="dialogue" {return ["ok":true,"system":"JSON","playback_id":"fixture"]}
            let obj=try JSONSerialization.jsonObject(with:Data((data?["content"] as! String).utf8)) as! JSON
            if obj["action"] as? String=="lookup" {return ["ok":true,"action":"lookup","query":title,"metadata_only":true]}
            precondition(obj["action"] as? String=="chat" && (obj["text"] as? String)?.contains("没连上") == true)
            return ["ok":true,"action":"chat"]
        },remote:model,catalogRemote:{_ in throw PetDialogue.Failure("fixture catalog unreachable")}){_ in}
        precondition(failure["catalog_failed"] as? Bool==true)
        print("PASS invalid lookup and unreachable catalog fail safely, no score/playing action")
    }

    static func shortHistory() async throws {
        let target=try CloudSettings.Target(endpoint:"https://api.kimi.com/coding/v1",model:"k3.2-flash")
        let other=try CloudSettings.Target(endpoint:"https://api.deepseek.com",model:"deepseek-flash")
        let user="今天有点累"
        let assistant="辛苦啦，休息一下吧。"
        let good=PetDialogue.ChatTurn(user:user,assistant:assistant,targetIdentity:target.wakeIdentity)
        let stale=PetDialogue.ChatTurn(user:"早上好",assistant:"你好",targetIdentity:target.wakeIdentity,createdAt:Date().addingTimeInterval(-301))
        let different=PetDialogue.ChatTurn(user:"秘密历史",assistant:"不应发给别的配置",targetIdentity:other.wakeIdentity)
        let score=PetDialogue.ChatTurn(user:"我要弹琴",assistant:"请提供乐谱",targetIdentity:target.wakeIdentity)
        let reply=try body(#"{"version":1,"action":"chat","text":"我在呢。"}"#)
        let local:PetDialogue.Local={path,_ in
            if path=="dialogue" {return ["ok":true,"system":"JSON","playback_id":"fixture"]}
            return ["ok":true,"action":"chat","text":"我在呢。"]
        }
        for (route,history,count) in [(target,[stale,good],4),(target,[different,good],4),
            (target,[score,good],4),(other,[good],2),(target,[good,good,good],6),(target,[],2)] {
            _=try await PetDialogue.run(.text("现在好多了"),target:route,key:{_ in "fixture"},history:history,local:local,remote:{req in
                let payload=try JSONSerialization.jsonObject(with:req.httpBody!) as! JSON
                let messages=payload["messages"] as! [[String:String]]
                precondition(messages.count==count && messages.last?["content"]=="现在好多了")
                if count>2 {precondition(messages[1]["content"]==user && messages[2]["content"]!.contains(assistant))}
                return reply
            },catalogRemote:{_ in fatalError("plain chat called catalog")}){_ in}
        }
        print("PASS explicitly supplied Kimi same-identity history max two turns/five minutes; rejects different provider/expired/score and default empty history")
    }

    static func main()async throws {
        let target=try CloudSettings.Target(endpoint:"https://api.deepseek.com",model:"deepseek-flash")
        let chat=#"{"version":1,"action":"chat","text":"小鱼在听。"}"#
        let live=CommandLine.arguments.dropFirst()==["--live"]
        var calls=0,submits=0,secrets=0
        let wav=try sample()
        try await compatible(wav,chat:chat)
        try await catalog()
        try await shortHistory()
        let reply=try body(chat)
        let key:(CloudSettings.Target)throws->String={_ in secrets+=1;return "fixture-credential"}
        let mock:PetDialogue.Remote={ request in
            calls+=1
            precondition(request.httpMethod=="POST" && request.value(forHTTPHeaderField:"Authorization")=="Bearer fixture-credential")
            if calls==1 {
                precondition(request.url?.absoluteString=="https://api.deepseek.com/v1/tools/asr")
                precondition(request.value(forHTTPHeaderField:"Content-Type")!.hasPrefix("multipart/form-data; boundary="))
                let raw=request.httpBody!
                precondition(raw.range(of:wav) != nil && raw.range(of:Data("name=\"file\"".utf8)) != nil)
                return try encode(["text":"你在吗","duration_ms":200])
            }
            precondition(request.url?.absoluteString=="https://api.deepseek.com/chat/completions")
            let json=try JSONSerialization.jsonObject(with:request.httpBody!) as! JSON
            let messages=json["messages"] as! [[String:String]]
            precondition(messages.count==2 && messages[0]["role"]=="system" && messages[0]["content"]!.contains("JSON"))
            precondition(messages[1]==["role":"user","content":"你在吗"])
            precondition(json["model"] as? String=="deepseek-flash")
            precondition((json["response_format"] as? [String:String])?["type"]=="json_object")
            precondition((json["thinking"] as? [String:String])?["type"]=="disabled")
            return reply
        }
        let local:PetDialogue.Local={path,data in
            if path=="dialogue" {
                if live {
                    let info=try await PetLocalAPI.exchange(path,nil)
                    precondition(info["playback_id"] as? String=="" && (info["system"] as? String)?.contains("canon")==true)
                    return info
                }
                return ["ok":true,"system":"JSON","playback_id":"fixture"]
            }
            precondition(path=="reply" && data?["content"] as? String==chat)
            precondition(data?["expected_playback_id"] as? String==(live ? "":"fixture"))
            precondition(data?["user_text"] as? String=="你在吗" && data?.count==4)
            submits+=1
            if live {return try await PetLocalAPI.exchange(path,data)}
            return ["ok":true,"action":"chat","spoken":true]
        }
        var transcript=""
        let result=try await PetDialogue.run(.wav(wav),target:target,key:key,local:local,remote:mock){
            if case .transcript(let words)=$0 {transcript=words}
        }
        precondition(result["spoken"] as? Bool==true && calls==2 && secrets==1 && submits==1 && transcript=="你在吗")
        print("PASS simulated WAV → multipart ASR → transcript → JSON chat → one local action, local desktop",live)
        let guardOnly:PetDialogue.Local={ path,_ in
            precondition(path=="dialogue")
            return ["ok":true,"playback_id":"","system":"JSON"]
        }
        for invalid in [Data(),try body(""),try body(chat,reason:"length"),try body(chat,reason:"tool_calls")] {
            do {
                _=try await PetDialogue.run(.text("你好"),target:target,key:key,local:guardOnly,remote:{_ in invalid}){_ in}
                fatalError("malformed response")
            } catch {}
        }
        let pending=Task {
            try await PetDialogue.run(.text("你好"),target:target,key:key,local:guardOnly,remote:{_ in
                try? await Task.sleep(nanoseconds:400_000_000)
                return reply
            }){_ in}
        }
        try await Task.sleep(nanoseconds:35_000_000)
        pending.cancel()
        do {_=try await pending.value;fatalError("late reply")}catch is CancellationError {}
        print("PASS malformed/truncated/tool and cancelled replies never submitted")
        if live {
            try await Task.sleep(nanoseconds:4_000_000_000)
            // Original short, isolated piano chord fixture for the model-response route.
            let content=#"{"version":1,"action":"score","score":{"title":"双手测试","version":3,"bpm":110,"ppq":48,"length_ticks":64,"notes":[{"midi":48,"hand":"left","at":0,"ticks":52,"velocity":47},{"midi":64,"hand":"right","at":0,"ticks":52,"velocity":55}]}}"#
            let ack=try await PetDialogue.run(.text("即兴弹一个和弦"),target:target,key:key,local:{
                try await PetLocalAPI.exchange($0,$1)
            },remote:{_ in try body(content)}){_ in}
            precondition(ack["phase"] as? String=="accepted" && ack["action"] as? String=="score")
            print("PASS mock JSON score → actual local bridge → desktop accepted",ack["command_id"] as! String)
        }
    }
}
