import Foundation

// Only an authorized voice interaction initiates a paid request. No MCP action or
// model output can select a credential, destination, prompt or microphone.
enum PetDialogue {
    typealias JSON = [String:Any]
    enum Input {case wav(Data),text(String)}
    enum Update {case stage(String),transcript(String)}
    struct Failure:LocalizedError {
        let message:String
        init(_ reason:String){message=reason}
        var errorDescription:String? {message}
    }
    struct ChatTurn {
        let user:String
        let assistant:String
        let targetIdentity:String
        var createdAt=Date()
    }
    typealias Local = (String,JSON?) async throws -> JSON
    typealias Remote = (URLRequest) async throws -> Data

    static func run(_ input:Input, target:CloudSettings.Target,
                    key:(CloudSettings.Target)throws->String = CloudSettings.apiKey,
                    history:[ChatTurn] = [],
                    local:Local, remote:Remote = post, catalogRemote:Remote = post,
                    update:(Update) async ->Void) async throws ->JSON {
        try Task.checkCancellation()
        if case .wav = input, target.transcriptionURL == nil {
            throw Failure("已选择本机转写，录音未发送。")
        }
        let turn=UUID().uuidString
        let contract=try await local("dialogue",nil)
        guard contract["ok"] as? Bool==true,
              let system=contract["system"] as? String,!system.isEmpty,
              let playback=contract["playback_id"] as? String else {
            throw Failure("未能获取乐谱约定，请检查本机 API。")
        }
        // Exact structured score text is local-only. Do not send its contents
        // to the remote dialogue model; the local receiver requires exact equality.
        if case .text(let entered)=input {
            let text=entered.trimmingCharacters(in:.whitespacesAndNewlines)
            if let start=text.firstIndex(of:"{") {
                let prefix=String(text[..<start]).trimmingCharacters(in:CharacterSet(charactersIn:" ：:"))
                if ["","原谱","请演奏原谱","请弹奏原谱","请唱原谱","请演奏这段原谱"].contains(prefix) {
                    guard text.unicodeScalars.count<=512,let bytes=String(text[start...]).data(using:.utf8),
                          let score=try? JSONSerialization.jsonObject(with:bytes) as? JSON,
                          let version=score["version"] as? Int,[1,2,3].contains(version) else {
                        throw Failure("请核对结构化原谱；较长乐谱请用本机 MCP 导入，不上传给对话模型。")
                    }
                    let payload:JSON=["version":1,"action":version==3 ? "score":"sing","score":score]
                    let raw=String(decoding:try JSONSerialization.data(withJSONObject:payload),as:UTF8.self)
                    return try await local("reply",["content":raw,"command_id":turn,"expected_playback_id":playback,"user_text":text])
                }
                throw Failure("请直接提交确切结构化原谱或用本机 MCP 导入，不上传私人乐谱。")
            }
        }
        try Task.checkCancellation()
        let token=try key(target)
        guard !token.isEmpty, token.utf8.count<=4096,
              token.rangeOfCharacter(from:.whitespacesAndNewlines.union(.controlCharacters))==nil else {
            throw Failure("请先在 API 设置中保存对应模型的密钥。")
        }
        // Neither the credential nor the audio crosses the local HTTP bridge.
        func request(_ stage:String,_ url:URL,_ mime:String,_ body:Data) async throws ->JSON {
            try Task.checkCancellation()
            var r=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:60)
            r.httpMethod="POST"
            r.httpBody=body
            r.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
            r.setValue(mime,forHTTPHeaderField:"Content-Type")
            r.setValue("application/json",forHTTPHeaderField:"Accept")
            let data:Data
            do {data=try await remote(r)}
            catch let problem as Failure {throw Failure(stage+" · "+problem.message)}
            try Task.checkCancellation()
            guard data.count<=2_097_152,let value=try? JSONSerialization.jsonObject(with:data) as? JSON else {
                throw Failure(stage+" · 服务未返回有效 JSON。")
            }
            return value
        }
        let message:String
        switch input {
        case .wav(let audio):
            guard (45...1_152_044).contains(audio.count),
                  audio.prefix(4).elementsEqual("RIFF".utf8),
                  audio.dropFirst(8).prefix(4).elementsEqual("WAVE".utf8) else {
                throw Failure("录音格式或时长异常，请重录。")
            }
            guard let url=target.transcriptionURL else{throw Failure("无法确定转写地址。")}
            let boundary="Whale-"+UUID().uuidString
            var payload=Data()
            if !target.transcriptionModel.isEmpty {
                payload.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\(target.transcriptionModel)\r\n".utf8))
            }
            payload.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"voice.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
            payload.append(audio)
            payload.append(Data("\r\n--\(boundary)--\r\n".utf8))
            await update(.stage("正在识别语音…"))
            let response=try await request("语音识别",url,
                                           "multipart/form-data; boundary="+boundary,payload)
            message=(response["text"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        case .text(let text):message=text.trimmingCharacters(in:.whitespacesAndNewlines)
        }
        guard (1...512).contains(message.unicodeScalars.count) else{
            throw Failure("没有听清，或输入超过 512 字，请再试一次。")
        }
        if case .wav = input {await update(.transcript(message))}
        await update(.stage("正在等待回复或乐谱…"))
        var messages=[["role":"system","content":system]]
        // Explicit user's consent is checked by PetDesk before supplying history.
        // Defense in depth: never send a prior turn across an API identity,
        // including any other provider, and independently enforce the 5min TTL.
        let endpoint=URL(string:target.endpoint)
        if endpoint?.host?.lowercased()=="api.kimi.com", endpoint?.path=="/coding/v1/chat/completions" {
            for prior in history.suffix(2) {
                let age=Date().timeIntervalSince(prior.createdAt)
                guard age>=0,age<=300,prior.targetIdentity==target.wakeIdentity,
                      ordinaryChatText(prior.user,max:512),ordinaryChatText(prior.assistant,max:120) else {continue}
                let encoded=try JSONSerialization.data(withJSONObject:["version":1,"action":"chat","text":prior.assistant])
                messages.append(["role":"user","content":prior.user])
                messages.append(["role":"assistant","content":String(decoding:encoded,as:UTF8.self)])
            }
        }
        messages.append(["role":"user","content":message])
        var payload:JSON=["model":target.model,"stream":false,"messages":messages]
        if target.isDeepSeek {
            payload["thinking"]=["type":"disabled"]
            payload["response_format"]=["type":"json_object"]
        }
        guard let url=URL(string:target.endpoint),url.scheme?.lowercased()=="https" else{throw Failure("请检查 API 地址。")}
        let response=try await request("对话",url,"application/json",try JSONSerialization.data(withJSONObject:payload))
        guard let choices=response["choices"] as? [JSON],choices.count==1,let first=choices.first,
              first["finish_reason"] as? String=="stop",let item=first["message"] as? JSON,
              item["role"] as? String=="assistant",
              item["tool_calls"]==nil || item["tool_calls"] is NSNull,
              item["function_call"]==nil || item["function_call"] is NSNull,
              item["refusal"]==nil || item["refusal"] is NSNull,
              let raw=item["content"] as? String, !raw.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              raw.utf8.count<=400*1024 else{
            throw Failure("回复为空、不完整或包含额外调用，未执行。可缩短乐谱后再试。")
        }
        // Keep content verbatim. The strict receiver rejects duplicate keys,
        // unknown actions, malformed scores and stale playback identities.
        await update(.stage("正在校验回复…"))
        try Task.checkCancellation()
        let verified=try await local("reply",["content":raw,"command_id":turn,"expected_playback_id":playback,"user_text":message])
        guard verified["action"] as? String=="lookup" else {return verified}
        // The strict local receiver validates the original literal query.
        // Never send the model's raw result, score, user utterance, history or API
        // key to another service. Catalog data cannot become music instructions.
        guard verified["ok"] as? Bool==true, verified["metadata_only"] as? Bool==true,
              let query=verified["query"] as? String, (1...64).contains(query.count),
              message.contains(query) else {throw Failure("未确认曲目名称，未联网查询。")}
        await update(.stage("正在查询公开乐谱书目…"))
        var candidates=[JSON]()
        var catalogFailed=false
        do {
            candidates=try await searchPublicCatalog(query,remote:catalogRemote)
        } catch is CancellationError {throw CancellationError()}
          catch {catalogFailed=true}
        try Task.checkCancellation()
        let answer:String
        if catalogFailed {
            answer="这次图书馆目录没连上，还没能核实乐谱。你有原谱的话，也可以发给我。"
        } else if let first=candidates.first,let year=first["year"] as? Int {
            answer="我在互联网档案馆找到了"+String(candidates.count)+"条旧版候选书目，最先一条标为"+String(year)+"年。还需核实版本和谱面才能演奏。"
        } else {
            answer="公开目录里暂时没查到年代合适的候选书目。把你有的原谱发给我，我就能按谱演奏。"
        }
        let spoken=String(decoding:try JSONSerialization.data(withJSONObject:["version":1,"action":"chat","text":answer]),as:UTF8.self)
        var result=try await local("reply",["content":spoken,"command_id":turn,"expected_playback_id":playback,"user_text":message])
        result["score_lookup"] = candidates
        result["catalog_failed"] = catalogFailed
        result["lookup"] = true
        return result
    }

    static func ordinaryChatText(_ text:String,max:Int)->Bool {
        guard (1...max).contains(text.unicodeScalars.count),
              text.rangeOfCharacter(from:.controlCharacters)==nil,
              !text.contains("{"),!text.contains("}"),!text.contains("["),
              !text.contains("]"),!text.contains("/"),!text.contains("\\"),
              !text.contains("http"),!text.contains("://") else {return false}
        return !["乐谱","曲谱","简谱","琴谱","五线谱","音符","唱","弹","演奏","音乐","歌词","歌曲","书目",
                  "文件","附件","路径","密码","密钥","API Key","api key"].contains(where:text.contains)
    }

    // Official Internet Archive metadata-only advanced search; historical printed
    // music topics, not audio. Never request item details, resources, files or OCR.
    // https://archive.org/advancedsearch.php
    static func searchPublicCatalog(_ query:String,remote:Remote) async throws ->[JSON] {
        guard (1...64).contains(query.count),query==query.trimmingCharacters(in:.whitespacesAndNewlines),
              query.unicodeScalars.allSatisfy({CharacterSet.letters.contains($0) ||
                  CharacterSet.decimalDigits.contains($0) || CharacterSet(charactersIn:" .-").contains($0)}) else {
            throw Failure("曲目名称格式不正确。")
        }
        let current=Calendar(identifier:.gregorian).component(.year,from:Date())
        let catalogQuery = "title:\""+query+"\" AND mediatype:texts AND (subject:\"Sheet music\" OR subject:\"Scores\") AND year:[1000 TO "+String(current-96)+"]"
        var url=URLComponents(string:"https://archive.org/advancedsearch.php")!
        url.queryItems=[URLQueryItem(name:"q",value:catalogQuery),
                        URLQueryItem(name:"fl[]",value:"title"),URLQueryItem(name:"fl[]",value:"year"),
                        URLQueryItem(name:"fl[]",value:"identifier"),URLQueryItem(name:"fl[]",value:"mediatype"),
                        URLQueryItem(name:"rows",value:"5"),URLQueryItem(name:"page",value:"1"),
                        URLQueryItem(name:"output",value:"json")]
        guard let endpoint=url.url else{throw Failure("目录地址构建失败。")}
        var request=URLRequest(url:endpoint,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
        request.httpMethod="GET"
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        try Task.checkCancellation()
        let bytes=try await remote(request)
        try Task.checkCancellation()
        guard bytes.count<=2_097_152,let object=try? JSONSerialization.jsonObject(with:bytes) as? JSON,
              let response=object["response"] as? JSON,
              let results=response["docs"] as? [JSON] else {throw Failure("目录未返回有效书目信息。")}
        // A date of a bibliographic record does not prove its edition or rights.
        // Older-than-cutoff year avoids treating an ambiguous date as a valid
        // 95-year-old edition. Only a human-verified exact source can enter playback.
        let normalized=query.lowercased()
        var found=[JSON]()
        for item in results.prefix(5) {
            guard let title=item["title"] as? String, (1...200).contains(title.count),
                  title.lowercased().contains(normalized),
                  item["mediatype"] as? String=="texts",
                  let rawYear=(item["year"] as? String) ?? (item["year"] as? Int).map(String.init),
                  rawYear.range(of:#"^[0-9]{4}$"#,options:.regularExpression) != nil,
                  let year=Int(rawYear), year>=1000, year<current-95,
                  let identifier=item["identifier"] as? String,
                  identifier.range(of:#"^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$"#,options:.regularExpression) != nil else {continue}
            let source="https://archive.org/details/"+identifier
            found.append(["title":title,"year":year,"catalog_url":source,"edition_verified":false])
        }
        return found
    }

    private final class DirectOnly:NSObject,URLSessionTaskDelegate {
        func urlSession(_ session:URLSession,task:URLSessionTask,
                        willPerformHTTPRedirection response:HTTPURLResponse,
                        newRequest request:URLRequest,
                        completionHandler:@escaping(URLRequest?)->Void) {
            completionHandler(nil)
        }
    }
    static func post(_ request:URLRequest) async throws ->Data {
        let configuration=URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage=nil
        configuration.httpShouldSetCookies=false
        configuration.urlCredentialStorage=nil
        configuration.urlCache=nil
        configuration.timeoutIntervalForResource=90
        let session=URLSession(configuration:configuration,delegate:DirectOnly(),delegateQueue:nil)
        defer {session.invalidateAndCancel()}
        do {
            let (bytes,response)=try await session.bytes(for:request)
            guard let http=response as? HTTPURLResponse else{throw Failure("未收到 API 回执。")}
            guard http.statusCode==200 else{throw failure(http.statusCode)}
            var data=Data()
            for try await byte in bytes {
                if data.count>=2_097_152 {throw Failure("返回过大，已取消接收。")}
                data.append(byte)
            }
            return data
        } catch let problem as Failure {throw problem}
          catch {
              try Task.checkCancellation()
              throw Failure("无法连接 API 或请求超时，未自动重试。请检查网络和接口设置。")
          }
    }
    static func failure(_ status:Int)->Failure {
        switch status {
        case 300...399:return Failure("已拒绝 API 重定向，请使用最终 HTTPS 接口地址。")
        case 401:return Failure("401 认证失败，请核对平台地址和密钥。")
        case 403:return Failure("403 访问被拒，请检查接口及模型权限。")
        case 402:return Failure("402 服务提示余额不足。")
        case 404:return Failure("404 请核对接口路径和模型名。")
        case 429:return Failure("429 请求过于频繁，请稍后再试。")
        default:return Failure("API 返回 HTTP \(status)，未执行动作。")
        }
    }
}
