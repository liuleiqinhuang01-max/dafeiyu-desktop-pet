import Foundation
import CoreFoundation
import CryptoKit

/// Shared wire contract for the app and its stdio adapter. No path, script,
/// volume, device, recording data or executable parameters.
typealias PetJSON = [String:Any]

struct PetCommand {
    static let version=1
    static let modes=["idle","follow","solo"]
    static let skins=["anime","chibi"]
    static let expressions=["neutral","happy","eyes_closed"]
    static let lifetimeMS=2500
    static let requestLimit=512*1024
    static let performanceModes=["piano_and_voice","piano_only"]
    static let queueLimit=16
    static let speechVoices=["yuyujiang","yuyujie"]
    private static let guardedTools:Set<String>=["enqueue_song","enqueue_performance","enqueue_piano","clear_queue",
        "remove_queued","skip_playback","stop_playback","play_song","play_performance"]
    static var nowMS:Int { Int(DispatchTime.now().uptimeNanoseconds/1_000_000) }
    static let idPattern="^[A-Za-z0-9_.:-]{1,64}$"
    private static let identifier:PetJSON=["type":"string","pattern":idPattern,"minLength":1,"maxLength":64]

    private enum Parameter {
        case id, flag, score, speech, options([String])
        var schema:PetJSON {
            switch self {
            case .id:return PetCommand.identifier
            case .flag:return ["type":"boolean"]
            case .score:return PetScore.schema
            case .speech:return ["type":"string","minLength":1,"maxLength":120,"description":"单行中文短句。仅供本机离线朗读。"]
            case let .options(values):return ["type":"string","enum":values]
            }
        }
        func accepts(_ raw:Any)->Bool {
            switch self {
            case .id:
                guard let s=raw as? String,s.utf8.count<=64,!s.isEmpty else{return false}
                return s.utf8.allSatisfy{(65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45,46,58,95].contains($0)}
            case .flag:return CFGetTypeID(raw as CFTypeRef)==CFBooleanGetTypeID()
            case .score:return raw is PetJSON
            case .speech:
                guard let s=raw as? String,(1...120).contains(s.unicodeScalars.count),
                      s.rangeOfCharacter(from:.controlCharacters)==nil,
                      s.rangeOfCharacter(from:.newlines)==nil else{return false}
                return s.range(of:"[一-鿿0-9]",options:.regularExpression) != nil
            case let .options(values):return (raw as? String).map(values.contains) ?? false
            }
        }
    }
    private struct Tool {
        let name:String, text:String
        var field:String?=nil
        var parameter:Parameter = .id
        var readOnly=false
        var schema:PetJSON {
            var props:PetJSON=["command_id":PetCommand.identifier.merging(["description":"可选的命令 ID。重试写操作请沿用同一 ID 和参数。"]){_,new in new}]
            if let field {props[field]=parameter.schema}
            if name=="enqueue_piano" {
                var score=PetScore.schema
                score["oneOf"]=(score["oneOf"] as? [PetJSON]).map{[$0[2]]}
                props["score"]=score
            }
            var required=readOnly && name != "wait_for_status" ? [] : [field].compactMap{$0}
            if name=="wait_for_status" {
                props["timeout_ms"]=["type":"integer","minimum":50,"maximum":15000,"default":10000] as PetJSON
            }
            if PetCommand.guardedTools.contains(name) {
                props["expected_playback_id"]=["type":"string","maxLength":64,"pattern":"^[A-Za-z0-9_.:-]{0,64}$",
                    "description":"可选。只在当前播放 ID 仍相同时执行。空串要求没有播放。"] as PetJSON
            }
            if name=="play_performance" || name=="enqueue_performance" {
                props["mode"]=Parameter.options(PetCommand.performanceModes).schema
                required.append("mode")
            }
            let schema:PetJSON=["type":"object","properties":props,"additionalProperties":false,
                                "required":required]
            return ["name":name,"description":text,"inputSchema":schema,
                    "annotations":["readOnlyHint":readOnly,"openWorldHint":false,"destructiveHint":name=="delete_saved_score"] as PetJSON]
        }
    }
    private static let definitions=[
        Tool(name:"get_status",text:"查询实际播放、待播队列、上次结束状态和 status_token。可传 query_id 查询写操作的最新阶段。",field:"query_id",readOnly:true),
        Tool(name:"wait_for_status",text:"等待状态变化。after 传刚读到的 state.status_token。播放进度、曲终、队列或控制变化即唤醒。到期正常返回 changed=false。",field:"after",readOnly:true),
        Tool(name:"list_saved_scores",text:"列出本机永久收藏的私有乐谱、ID、题名及演出形式。",readOnly:true),
        Tool(name:"play_saved_score",text:"按永久收藏 ID 点播已保存谱面，必要时自动准备。",field:"library_id"),
        Tool(name:"delete_saved_score",text:"明确删除本机收藏的这一份谱面，不删除来源文件。",field:"library_id"),
        Tool(name:"start_random_show",text:"持续随机演出，直到停止。模式 mixed 混合、piano 钢琴、vocal 弹唱。",field:"mode",parameter:.options(["mixed","piano","vocal"])),
        Tool(name:"list_songs",text:"列出当前桌宠已核对的内置曲目 ID、标题、作曲者和时长。曲库外不能仅凭曲名猜谱。",readOnly:true),
        Tool(name:"speak_text",text:"本机 Fishy 说一句中文，最多 120 字。不会打断正在演奏的音乐。按命令 ID 查合成、发声和完成状态。",field:"text",parameter:.speech),
        Tool(name:"stop_speaking",text:"立即结束当前说话或取消合成，不影响乐曲。"),
        Tool(name:"set_speech_voice",text:"选择统一角色声线。yuyujiang 鱼鱼酱，yuyujie 鱼鱼姐。同步说话、哼唱、歌声。",field:"voice",parameter:.options(speechVoices)),
        Tool(name:"enqueue_piano",text:"仅将用户实际提供且有权本机使用的原谱、版本来源明确且出版至少95年的公版原谱或原创练习的 v3 双手钢琴谱直接加入待播。不猜谱、不补缺、不模仿或抓取受保护作品。空闲立即开始，用完释放，不占临时谱缓存。",field:"score",parameter:.score),
        Tool(name:"import_score",text:"导入并永久收藏用户实际提供且有权本机使用的乐谱、已核实至少95年的公版原谱或原创练习，返回 score_id。只限所给材料，不猜谱、不补缺，私谱不公开。v3 双手钢琴用绝对 tick，同一 at 表示和弦，可标 left/right，不需歌词。v1/2 中文弹唱由本机 Seed-VC 按选定 Fishy 声线预生成歌声，首次需等待。用 get_status(query_id=导入命令 ID) 查询 operation.available。",field:"score",parameter:.score),
        Tool(name:"play_performance",text:"立即播放临时 score_id，替换当前播放并清空待播。v3 钢琴谱用 piano_only，v1/2 唱谱用 piano_and_voice。希望接播请用 enqueue_performance。",field:"score_id"),
        Tool(name:"discard_score",text:"遗忘指定的临时乐谱与歌声，同时取消它的合成或播放。",field:"score_id"),
        Tool(name:"play_song",text:"按 list_songs 的 song_id 立即点歌，卡农是 canon。替换当前独奏并清空待播。希望接播请用 enqueue_song。",field:"song_id"),
        Tool(name:"enqueue_song",text:"将内置 song_id 加到队尾，忙时不打断，空闲时立即演奏，最多待播 16 首。queue_id 即本次命令 ID。",field:"song_id"),
        Tool(name:"enqueue_performance",text:"按 score_id 追加已就绪的临时谱，v3 用 piano_only，v1/2 用 piano_and_voice。空闲时立即播放，否则等当前及前序曲目结束。",field:"score_id"),
        Tool(name:"remove_queued",text:"按 queue_id 移除一项待播，不影响正在演奏的曲目。",field:"queue_id"),
        Tool(name:"clear_queue",text:"取消全部待播曲目，保留当前播放。"),
        Tool(name:"skip_playback",text:"跳过当前演奏，接下一首。没有下一首则恢复跟弹或待机。"),
        Tool(name:"stop_playback",text:"停止当前演奏，取消全部待播，恢复此前的跟弹或待机。关闭跟弹请用 set_mode idle。"),
        Tool(name:"set_mode",text:"idle 停止并待机，solo 进入独奏待命，follow 在本机开始系统声音跟弹，可能需要用户授权。",field:"mode",parameter:.options(modes)),
        Tool(name:"set_skin",text:"切换二次元或 Q 版外观。",field:"skin",parameter:.options(skins)),
        Tool(name:"set_expression",text:"设置当前表情。neutral 自然，happy 开心，eyes_closed 闭眼。",field:"expression",parameter:.options(expressions)),
        Tool(name:"set_piano_enabled",text:"设置桌宠琴声开关。独奏期间关闭会停止独奏。",field:"enabled",parameter:.flag),
        Tool(name:"set_humming_enabled",text:"设置跟弹空隙的轻哼开关。",field:"enabled",parameter:.flag)
    ]
    static var tools:[PetJSON] {definitions.map(\.schema)}
    let name:String, id:String, value:String
    let arguments:PetJSON
    var performanceMode:String? { name=="enqueue_piano" ? "piano_only" : name=="play_performance" || name=="enqueue_performance" ? arguments["mode"] as? String:nil }
    var expectedPlaybackID:String? {arguments["expected_playback_id"] as? String}
    var enqueue:Bool {name=="enqueue_song" || name=="enqueue_performance" || name=="enqueue_piano"}
    let waitMS:Int
    private(set) var score:PetScore?
    let deadline:Int
    var readOnly:Bool {name=="get_status" || name=="list_songs" || name=="list_saved_scores" || name=="wait_for_status"}
    var enabled:Bool {value=="true"}
    var wire:PetJSON {["version":Self.version,"deadline_ms":deadline,"name":name,"arguments":arguments]}

    struct Failure:Error {
        let id:String,code:String,message:String
        init(_ id:String,_ code:String,_ message:String) {self.id=id;self.code=code;self.message=message}
        var json:PetJSON {["code":code,"message":message]}
        func response(_ state:PetJSON?=nil)->PetJSON {
            PetCommand.reply(id,phase:"failed",state:state,error:json)
        }
    }
    static func reply(_ id:String,phase:String,state:PetJSON?,error:PetJSON?=nil)->PetJSON {
        ["version":version,"command_id":id,"phase":phase,"ok":error==nil,
         "state":state as Any? ?? NSNull(),"error":error as Any? ?? NSNull()]
    }
    init(name:String,arguments:PetJSON,deadline:Int?=nil) throws {
        let generated=UUID().uuidString
        let raw=arguments["command_id"] ?? generated
        guard Parameter.id.accepts(raw),let requestID=raw as? String else{
            throw Failure(generated,"invalid_arguments","command_id 格式错误")
        }
        guard let def=Self.definitions.first(where:{$0.name==name}) else{
            throw Failure(requestID,"unknown_tool","未提供这项工具")
        }
        var args=arguments.filter{$0.key != "command_id"}
        if name=="wait_for_status" {
            guard let n=(args.removeValue(forKey:"timeout_ms") ?? 10000) as? NSNumber,
                  CFGetTypeID(n) != CFBooleanGetTypeID(), !["f","d"].contains(String(cString:n.objCType)),
                  let ms=n as? Int, (50...15000).contains(ms) else {
                throw Failure(requestID,"invalid_arguments","timeout_ms 须为 50 至 15000 之间的整数")
            }
            waitMS=ms
        } else {waitMS=0}
        if Self.guardedTools.contains(name),let expected=args.removeValue(forKey:"expected_playback_id") {
            guard let token=expected as? String, token.isEmpty || Parameter.id.accepts(token) else {
                throw Failure(requestID,"invalid_arguments","expected_playback_id 须为合法播放 ID 或空串")
            }
        }
        if name=="play_performance" || name=="enqueue_performance" {
            guard let mode=args.removeValue(forKey:"mode") as? String, Self.performanceModes.contains(mode) else {
                throw Failure(requestID,"invalid_arguments","mode 须为 piano_only 或 piano_and_voice")
            }
        }
        guard args.keys.allSatisfy({$0==def.field}) else{
            throw Failure(requestID,"invalid_arguments","存在未定义的参数")
        }
        if let field=def.field,let arg=args[field] {
            guard def.parameter.accepts(arg) else {throw Failure(requestID,"invalid_arguments","参数 \(field) 的类型或值不正确")}
            if case .score=def.parameter,let raw=arg as? PetJSON {
                do {
                    score=try PetScore(raw)
                    if name=="enqueue_piano",score?.pianoOnly != true {
                        throw Failure(requestID,"invalid_score","直接入队只接受 v3 双手钢琴谱")
                    }
                    let canonical=try JSONSerialization.data(withJSONObject:raw,options:[.sortedKeys,.withoutEscapingSlashes])
                    let limit=score?.pianoOnly==true ? 384:56
                    guard canonical.count<=limit*1024 else{throw Failure(requestID,"invalid_score","单次谱面超过 \(limit) KiB")}
                    value=Data(SHA256.hash(data:canonical)).base64EncodedString()
                } catch let failure as Failure {throw failure}
                  catch {throw Failure(requestID,"invalid_score",error.localizedDescription)}
            } else if case .speech=def.parameter,let text=arg as? String {
                value=Data(SHA256.hash(data:Data(text.utf8))).base64EncodedString()
            } else {value=arg as? String ?? ((arg as? Bool)==true ? "true":"false")}
        } else {
            guard def.field==nil || (def.readOnly && name != "wait_for_status") else{throw Failure(requestID,"invalid_arguments","缺少必要参数")}
            value=""
        }
        self.id=requestID;self.name=name
        let latest=Self.nowMS+Self.lifetimeMS+waitMS
        guard (deadline ?? latest)<=latest else {throw Failure(requestID,"invalid_request","截止时间无效")}
        self.deadline=deadline ?? latest
        var data=arguments;data["command_id"]=requestID;self.arguments=data
    }

    init(wire:PetJSON) throws {
        let args=wire["arguments"] as? PetJSON
        let id=(args?["command_id"] as? String).flatMap{Parameter.id.accepts($0) ? $0:nil} ?? UUID().uuidString
        guard let version=wire["version"] as? Int,version==Self.version,
              CFGetTypeID(wire["version"] as CFTypeRef) != CFBooleanGetTypeID() else{
            throw Failure(id,"unsupported_version","需要大肥鱼控制协议 v1")
        }
        guard wire.count==4,let name=wire["name"] as? String,let args,args["command_id"] != nil,
              let end=wire["deadline_ms"] as? Int,end<=Self.nowMS+Self.lifetimeMS+(name=="wait_for_status" ? 15000:0) else{
            throw Failure(id,"invalid_request","控制请求格式错误")
        }
        try self.init(name:name,arguments:args,deadline:end)
    }
}
