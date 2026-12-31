import AppKit
import Foundation

/// The private build owns the local HTTP service for exactly the lifetime
/// of the user's control switch. It never binds a TCP port.
final class PetLocalAPI {
    private var server:Process?
    private var lifetime:FileHandle?
    private var epoch=UUID()
    var running:Bool {server?.isRunning==true}
    func start(_ retry:Bool=true) {
        guard let root=PetLocal.root,!running else{return}
        let token=UUID()
        epoch=token
        let task=Process(),pipe=Pipe()
        task.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
        task.arguments=["-IB",root.appendingPathComponent("DafeiyuMCP/pet_api.py").path,"--serve",PetIPC.root]
        task.environment=PetLocal.environment
        task.standardInput=pipe
        task.standardOutput=FileHandle.nullDevice
        task.standardError=FileHandle.nullDevice
        task.terminationHandler={ [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline:.now()+0.35){
                guard let self,self.epoch==token else{return}
                self.stop()
                if retry {self.start(false)}
            }
        }
        do {
            try task.run()
            lifetime=pipe.fileHandleForWriting
            server=task
        } catch {stop()}
    }
    func stop(){
        epoch=UUID()
        try? lifetime?.close()
        lifetime=nil
        server=nil
    }
    deinit {stop()}

    // A caller can only request the contract, submit one response or use the
    // offline command path. Cloud credentials and WAV data stay out of curl.
    @MainActor func call(_ path:String,_ data:PetJSON?) async throws ->PetJSON {
        try Task.checkCancellation()
        guard running else{
            throw PetDialogue.Failure("本机 API 未启动，请检查控制开关。")
        }
        // The Python process can be running before the socket starts listening.
        // Wait for readiness only before a read. Never replay a POST.
        if path=="dialogue",data==nil {
            for _ in 0..<18 {
                if FileManager.default.fileExists(atPath:PetIPC.root+"/api.sock") {break}
                try await Task.sleep(nanoseconds:60_000_000)
            }
        }
        return try await Self.exchange(path,data)
    }
    @MainActor static func exchange(_ path:String,_ data:PetJSON?) async throws ->PetJSON {
        try Task.checkCancellation()
        guard ["dialogue","reply","command"].contains(path) else{throw PetDialogue.Failure("未提供此接口。")}
        let body=try data.map {try JSONSerialization.data(withJSONObject:$0,options:.withoutEscapingSlashes)} ?? Data()
        guard body.count<=512*1024 else{throw PetDialogue.Failure("返回的乐谱过大，请缩短后重试。")}
        var args=["-q","--silent","--noproxy","*","--max-time","8","--unix-socket",PetIPC.root+"/api.sock"]
        if data != nil {args += ["--header","Content-Type: application/json","--data-binary","@-"]}
        args.append("http://localhost/v1/"+path)
        let raw:Data?=try await withCheckedThrowingContinuation { continuation in
            do {
                try PetHelper().run(URL(fileURLWithPath:"/usr/bin/curl"),args,input:body,limit:640_000,timeout:10) {
                    continuation.resume(returning:$0)
                }
            } catch {continuation.resume(throwing:error)}
        }
        guard let raw,let reply=try? JSONSerialization.jsonObject(with:raw) as? PetJSON else{
            let message=path=="dialogue" ? "本机服务未就绪，尚未发送。" :
                (path=="reply" ? "已收到云端回复，未确认桌宠是否执行。" : "未收到本机回执，请核对桌宠状态。")
            throw PetDialogue.Failure(message)
        }
        guard reply["ok"] as? Bool==true else{
            let error=reply["error"] as? PetJSON
            throw PetDialogue.Failure(error?["message"] as? String ?? "回复不符合约定，未执行。")
        }
        return reply
    }
}

/// No conversation window. The user opts into a specific voice route once.
/// Wake → one short utterance → at most one action → rearm after playback.
final class PetDesk:NSObject {
    private let api:PetLocalAPI
    private let defaults:UserDefaults
    private let blocked:()->Bool
    private let display:(String,Double)->Void
    private let voice=PetVoiceInput()
    private let handsFree=PetRecording(wake:true)
    private let wake=PetWake()
    private let wakeKey="wakeConsentV1"
    private var request:Task<Void,Never>?
    private var turn=UUID()
    private var paused=false
    private var timers=[NSObjectProtocol]()
    private var watch:Timer?
    private var resumeAt=Date.distantPast
    private var configuring=false
    private var armed=false
    private struct RecentChat {
        let turn:PetDialogue.ChatTurn
        let time:Date
    }
    private var chatHistory=[RecentChat]()
    private var chatIdentity:String?
    private func clearChat(){
        chatHistory.removeAll()
        chatIdentity=nil
    }
    private func context(_ target:CloudSettings.Target?)->[PetDialogue.ChatTurn]{
        guard CloudSettings.contextAllowed(defaults,target),let identity=target?.wakeIdentity else {clearChat();return []}
        if chatIdentity != identity {clearChat()}
        chatHistory.removeAll { Date().timeIntervalSince($0.time)>300 }
        return chatHistory.map(\.turn)
    }
    private(set) var lastError=""
    var listening:Bool {voice.active || handsFree.active}
    var busy:Bool {listening || request != nil}
    private var offline:Bool {
        defaults.bool(forKey:CloudSettings.offlineKey) || defaults.string(forKey:wakeKey)=="local"
    }
    private var target:CloudSettings.Target? {offline ? nil : CloudSettings.saved(defaults)}
    private var identity:String? {
        if offline || defaults.string(forKey:CloudSettings.endpointKey)==nil {return "local"}
        return target?.wakeIdentity
    }
    var enabled:Bool {if let id=identity {return defaults.string(forKey:wakeKey)==id};return false}
    var wakeTitle:String {armed ? "正在听唤醒词「大肥鱼」":(enabled ? "语音唤醒已开启":"喊「大肥鱼」唤醒")}

    init(_ api:PetLocalAPI,defaults:UserDefaults,blocked:@escaping()->Bool,display:@escaping(String,Double)->Void) {
        self.api=api
        self.defaults=defaults
        self.blocked=blocked
        self.display=display
        super.init()
        observeSession()
    }
    deinit {
        watch?.invalidate()
        for token in timers {NSWorkspace.shared.notificationCenter.removeObserver(token)}
        DistributedNotificationCenter.default().removeObserver(self)
    }
    private func observeSession(){
        let center=NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification,NSWorkspace.screensDidSleepNotification,NSWorkspace.sessionDidResignActiveNotification] {
            timers.append(center.addObserver(forName:name,object:nil,queue:.main){ [weak self] _ in
                Task { @MainActor in self?.suspend() }
            })
        }
        for name in [NSWorkspace.didWakeNotification,NSWorkspace.screensDidWakeNotification,NSWorkspace.sessionDidBecomeActiveNotification] {
            timers.append(center.addObserver(forName:name,object:nil,queue:.main){ [weak self] _ in
                Task { @MainActor in self?.paused=false;self?.delay() }
            })
        }
        let distributed=DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked","com.apple.screenIsUnlocked"] {
            distributed.addObserver(self,selector:#selector(lockChanged(_:)),name:NSNotification.Name(name),object:nil)
        }
    }
    private var locked=false
    @objc private func lockChanged(_ event:Notification){
        locked=event.name.rawValue=="com.apple.screenIsLocked"
        if locked {suspend()} else {paused=false;delay()}
    }
    private func suspend(){
        paused=true
        clearChat()
        silenceWake()
        if busy {abandon()}
        display("",0)
    }
    func restoreWake(){
        guard enabled,watch==nil else{return}
        let timer=Timer(timeInterval:0.35,repeats:true){ [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        watch=timer
        RunLoop.main.add(timer,forMode:.common)
        poll()
    }
    private func delay(){resumeAt=Date().addingTimeInterval(1.1)}
    func silenceWake(){
        wake.stop()
        armed=false
        delay()
    }
    private func poll(){
        _=context(target) // Enforce time-to-live even during idle.
        guard enabled else{stopWake();return}
        if blocked() || paused || locked || busy || configuring || !api.running {
            if wake.active {silenceWake()}
            if blocked() {delay()}
            return
        }
        guard !wake.active,Date()>=resumeAt else{return}
        wake.start(ready:{ [weak self] in
            self?.armed=true
        },hit:{ [weak self] in
            guard let self else{return}
            self.armed=false
            self.delay()
            guard self.enabled,!self.paused,!self.locked,!self.busy,!self.blocked(),!self.configuring else{return}
            self.capture()
        },failure:{ [weak self] reason in
            self?.disableWake()
            self?.fail(reason)
        },command:target?.transcriptionURL == nil ? { [weak self] phrase in
            guard let self else{return}
            self.armed=false
            self.delay()
            guard self.enabled,!self.paused,!self.locked,!self.busy,!self.blocked(),!self.configuring else{return}
            self.startTurn(.text(phrase),target:self.target)
        } : nil,heard:{ [weak self] phrase in
            // Only text after an explicitly enabled wake word. No ambient
            // transcript or recording is saved. Let the owner see what is heard.
            self?.display(phrase.isEmpty ? "我在听，继续说呀…" : "听到：" + String(phrase.prefix(40)),5)
        })
    }
    private func stopWake(){
        watch?.invalidate();watch=nil
        silenceWake()
    }
    private func disableWake(){
        defaults.removeObject(forKey:wakeKey)
        clearChat()
        stopWake()
        if busy {abandon()}
    }
    func toggleWake(){
        if enabled {
            disableWake()
            display("已关闭语音唤醒",3)
        } else {
            configure(controlEnabled:true,enableControl:{true})
        }
    }
    func configure(controlEnabled:Bool,enableControl:()->Bool){
        guard !busy,!configuring else{return}
        configuring=true
        silenceWake()
        defer {configuring=false}
        guard let enable=CloudSettings.show(defaults,controlEnabled:controlEnabled) else{return}
        disableWake()
        lastError=""
        guard enable else{display("语音唤醒已关闭",3);return}
        guard let id=identity else{fail("请检查语音与 API 设置。");return}
        guard controlEnabled || enableControl() else {fail("本机控制未能启动。");return}
        if !api.running {api.start()}
        guard api.running else{fail("本机 API 未能启动。");return}
        defaults.set(id,forKey:wakeKey)
        restoreWake()
        display("已开启唤醒，叫我「大肥鱼」吧",4)
    }

    private func capture(){
        guard !busy, enabled, let route=identity else{return}
        silenceWake()
        let selected=target
        let id=UUID()
        turn=id
        lastError=""
        // Only show post-wake text locally; no partial reaches the API.
        let update:(String)->Void={ [weak self] message in
            guard let self,self.turn==id else{return}
            if message=="正在听，请说话…" || message.hasPrefix("我在听，") {
                self.display("我在听，请说…",18)
            } else if !message.hasPrefix("正在") {
                self.display("听到：" + String(message.prefix(40)),5)
            }
        }
        func captured(_ result:Result<PetDialogue.Input,Error>) {
            guard self.turn==id else{return}
            guard self.enabled,self.identity==route,!self.blocked(),!self.locked,!self.paused else {
                self.finish("语音已取消，没有发送。");return
            }
            switch result {
            case .success(let input):self.startTurn(input,target:selected)
            case .failure(let error):self.fail(error.localizedDescription)
            }
        }
        if selected?.transcriptionURL != nil {
            handsFree.start(update:update){captured($0.map(PetDialogue.Input.wav))}
        } else {
            voice.wakeTimeout=7
            voice.start(update:update){captured($0.map(PetDialogue.Input.text))}
        }
    }
    func abandon(){
        let submitted=request != nil
        turn=UUID()
        clearChat()
        voice.cancel();handsFree.cancel()
        request?.cancel()
        finish(submitted ? "已取消等待，已发出的请求无法撤回。":"已取消录音，未发送。")
    }
    private func startTurn(_ input:PetDialogue.Input,target:CloudSettings.Target?){
        let id=UUID()
        turn=id
        var transcript:String? = nil
        if case .text(let text)=input { transcript=text }
        let history=context(target)
        display(transcript.map { "听到：" + String($0.prefix(40)) } ?? "正在识别语音…",12)
        let api=self.api
        request=Task { @MainActor [weak self] in
            do {
                guard self?.turn==id,self?.enabled==true else{throw CancellationError()}
                let reply:PetJSON
                if let target {
                    reply=try await PetDialogue.run(input,target:target,history:history,local:{try await api.call($0,$1)}){update in
                        switch update {
                        case .stage(let message):
                            self?.stage(message,id:id)
                        case .transcript(let words):
                            transcript=words
                            self?.stage("听到：" + String(words.prefix(40)),id:id)
                        }
                    }
                } else if case .text(let command)=input {
                    reply=try await api.call("command",["command_id":id.uuidString,"text":command])
                } else {throw PetDialogue.Failure("本机输入不可用。")}
                guard let self,self.turn==id else{return}
                // Context is opt-in, bounded and tightly bound to this Kimi
                // configuration. Music requests/results and lookup are excluded.
                if let target, CloudSettings.contextAllowed(self.defaults,target),
                   self.identity==target.wakeIdentity,
                   reply["action"] as? String=="chat",reply["lookup"]==nil,
                   let spoken=reply["text"] as? String, let words=transcript,
                   !words.contains("{"), !words.contains("}"),
                   !["乐谱","曲谱","原谱","歌词","唱","演奏","弹","歌曲","点歌","音符","下一首","钢琴","查谱"].contains(where:{words.contains($0)}) {
                    self.chatIdentity=target.wakeIdentity
                    self.chatHistory.append(.init(turn:.init(user:String(words.prefix(240)),assistant:String(spoken.prefix(120)),targetIdentity:target.wakeIdentity),time:Date()))
                    self.chatHistory=Array(self.chatHistory.suffix(2))
                }
                self.handle(reply)
            } catch {
                guard let self,self.turn==id else{return}
                self.fail(error.localizedDescription)
                if error is CloudSettings.Problem {self.disableWake()}
            }
        }
    }
    @MainActor private func stage(_ text:String,id:UUID){
        if turn==id {display(text,90)}
    }
    private func handle(_ reply:PetJSON){
        if reply["action"] as? String=="chat",let text=reply["text"] as? String {
            finish(text,seconds:max(4,Double(text.count)*0.25))
            return
        }
        let title=reply["title"] as? String ?? (reply["score"] as? PetJSON)?["title"] as? String
        switch reply["phase"] as? String {
        case "queued":finish("已加入待播  "+(title ?? ""))
        case "accepted":
            let state=reply["state"] as? PetJSON
            finish(state?["speech"] != nil ? "正在准备语音…":"准备演奏  "+(title ?? ""))
        case "completed":finish("已执行")
        default:finish("请查看桌宠当前状态。")
        }
    }
    private func fail(_ message:String){
        lastError=message
        finish(message,seconds:9)
    }
    private func finish(_ message:String,seconds:Double=4){
        request=nil
        turn=UUID()
        delay()
        if !paused && !locked {display(message,seconds)}
    }
    func speechFailed(){
        if !busy {fail("朗读失败，请检查 Fishy 和声音输出。")}
    }
    func close(revoke:Bool=false){
        if revoke {disableWake()} else {stopWake()}
        clearChat()
        if busy {abandon()}
        display("",0)
    }
}
