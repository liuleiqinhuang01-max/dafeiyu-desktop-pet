import AppKit
import QuartzCore
import UniformTypeIdentifiers

private var clock:Double { CACurrentMediaTime() }
private enum Mode {case ready, soloReady, opening, live, demo, score, failed}

// The pet owns the FIFO. A disconnected host neither cancels a request
// nor needs to resend it. Only opaque IDs leave the app for temporary scores.
private struct PendingPlayback {
    let id:String, song:ScoreSong, duet:Performance?, performanceMode:String?
    var json:PetJSON {
        var item:PetJSON=["queue_id":id]
        if let performanceMode {
            item["score_id"]=song.id
            item["mode"]=performanceMode
        } else {item["song_id"]=song.id}
        return item
    }
}

// Coalesce live meter, finger and frame changes. A read never advances the
// status token. Control operations and transport transitions publish promptly.
private struct StatusStamp:Equatable {
    let mode:Mode, preview:Bool, playbackID:String?, progress:Int, buffering:Bool, playing:Bool
    let chibi:Bool, expression:String, keys:Bool, voice:Bool, visible:Bool
    let speechID:String?, speaking:Bool, api:Bool
    let style:PianoCharacter.Style
    let revision:UInt64, preparing:String?, prepared:Int, generationSeq:Int, available:Bool
}

private final class PetView:NSView {
    weak var app:WhaleApp?
    override var isFlipped:Bool {true}
    override var isOpaque:Bool {false}
    var ratio:Double {bounds.width/720}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool{true}
    override func draw(_ dirtyRect:NSRect) {
        guard let ctx=NSGraphicsContext.current?.cgContext,let app else {return}
        ctx.clear(bounds)
        ctx.saveGState()
        ctx.translateBy(x:bounds.width/2,y:0)
        ctx.scaleBy(x:ratio,y:ratio)
        if let pose=app.dock?.walkingPose {ctx.translateBy(x:0,y:-pose.bob);ctx.rotate(by:pose.lean)}
        if app.dock?.peekOnly==true {
            // During autonomous peek show only the face/head. No hit target or sound.
            ctx.clip(to:CGRect(x:-190,y:0,width:380,height:205))
        }
        app.presentScore()
        app.stage.draw(Pen(ctx),clock)
        ctx.restoreGState()
        if app.dock?.peekOnly != true {app.caption.draw(in:bounds)}
    }
    func point(_ e:NSEvent)->CGPoint {
        let p=convert(e.locationInWindow,from:nil)
        return pt(p.x/ratio-360,p.y/ratio)
    }
    override func mouseDown(with e:NSEvent){
        guard let app else{return}
        if app.dock.tucked {app.dock.reveal()}
        let location=point(e)
        let p=Keys.layoutPoint(location)
        if e.modifierFlags.contains(.control) || (p.y>489 && p.x>246) {rightMouseDown(with:e)}
        else if p.y>489 && p.x < -216 { app.toggle() }
        else if p.y>489 && (-216 ... -119).contains(p.x) {app.switchSound(keys:true)}
        else if p.y>489 && (60...168).contains(p.x) {app.switchSound(keys:false)}
        else if p.y>489 && (169...246).contains(p.x) {app.changeSkin()}
        else if p.y>489 && (-118 ... -52).contains(p.x) {app.audition()}
        else if let k=Keys.hit(location) {app.manual(k)}
        else if e.clickCount==2 {app.toggle()}
        else {
            app.stage.forceBlink=clock
            app.dock.down(at:NSEvent.mouseLocation)
        }
    }
    override func mouseDragged(with e:NSEvent) {
        if app?.dock.dragging==true {app?.dock.move(to:NSEvent.mouseLocation)}
        else if app?.touching==true {app?.manual(Keys.hit(point(e)))}
    }
    override func mouseUp(with e:NSEvent){
        if app?.dock.dragging==true {app?.dock.up(at:NSEvent.mouseLocation)}
        else {app?.endManual()}
    }
    override func rightMouseDown(with e:NSEvent){
        guard let app else{return}
        app.refreshMenu()
        NSMenu.popUpContextMenu(app.menu,with:e,for:self)
    }
}
private final class WhaleApp:NSObject,NSApplicationDelegate,NSMenuDelegate {
    let stage=Stage()
    let caption=PetCaption()
    private let grab=SystemAudio()
    private let io=DispatchQueue(label:"local.tide.controls",qos:.userInitiated)
    private var piano:PianoMonitor?
    private let appMeter = OtherAppMeter()
    private var character = PianoCharacter()
    private var mode=Mode.ready
    private var controlListener:PetListener?
    private let history=PetHistory()
    private let localAPI=PetLocalAPI()
    private var desk:PetDesk?
    private func voiceDesk()->PetDesk {
        if let desk {return desk}
        let item=PetDesk(localAPI,defaults:defaults,blocked:{ [weak self] in
            guard let self else{return true}
            return self.speech != nil || self.performance != nil || self.preview>0 || self.mode == .demo
                || self.mode == .opening || self.mode == .live || self.controlListener==nil
        },display:{ [weak self] text,seconds in
            self?.caption.show(text,seconds:seconds)
            self?.view.needsDisplay=true
        })
        desk=item
        return item
    }
    private var speech:PetSpeech?
    private var resumeSpeech:Mode = .ready
    private var speechVoice:String {defaults.string(forKey:"fishyVoice") ?? "yuyujiang"}
    private func endSpeech(_ phase:String,restore:Bool=true) {
        guard let current=speech else{return}
        current.stop()
        speech=nil
        let saved=resumeSpeech
        resumeSpeech = .ready
        let failed=phase=="failed"
        let error=failed ? PetCommand.Failure(current.id,"speech_failed","语音生成或播放失败，请检查本机 Fishy 依赖和声音输出").json:nil
        history.set(current.id,phase,error)
        stage.scoreMouth=nil;stage.output=0
        stage.status="跟弹";stage.detail=""
        if failed {desk?.speechFailed()}
        if restore && saved == .live {begin()}
        else if restore && saved == .soloReady {mode = .soloReady;stage.status="待奏";stage.detail="选择曲目"}
        view.needsDisplay=true
    }
    #if VERIFY_IPC
    private lazy var savedScores=SavedScores(folder:FileManager.default.temporaryDirectory.appendingPathComponent("DafeiyuMenuTest-"+UUID().uuidString))
    #else
    private lazy var savedScores=SavedScores()
    #endif
    private var showMode:String?
    private var showSeen=[String]()
    private var showFailed=Set<String>()
    private var savedWaiting:(library:String, runtime:String, prepare:String, request:String, voice:String, started:TimeInterval)?
    private var preparationHintID:String?
    private var playbackID:String?
    private var pending=[PendingPlayback]()
    private var lastPlayback:PetJSON?
    private var statusToken=UUID().uuidString
    private var lastStamp:StatusStamp?
    private var signalScheduled=false
    private var singingJob:SingingJob?
    private var performances=[String:Performance]()
    private var pianoScores=[String:ScoreSong]()
    private var renderedScores=[String:(id:String,info:PetJSON)]()
    private var performance:Performance?
    private var followID:String?
    private var applyingControl=false
    private var controlError=false
    private var serial=0
    private var panel:NSPanel!
    private(set) var dock:WindowDock!
    private var bar:NSStatusItem!
    private let view=PetView()
    let menu=NSMenu()
    private var timer:Timer!
    private let defaults=UserDefaults.whale
    private var lastInput=0.0, lastAudio=0.0, lastVisual=0.0, lastDraw=0.0
    private var demoStart=0.0, lastStep = -1
    private lazy var library=ScoreLibrary.load()
    private var currentSong:ScoreSong?
    private var solo:ScoreCursor?
    private var lastProgress=0.0, previousSample = -1
    private var audit:SoloAudit?
    private var auditNext=CommandLine.arguments.contains("--solo-audit")
    private var savedKeys=true
    private var resumeAfterScore=false
    private var lastError=""
    private var latest:Int?
    var touching=false
    private var release=0.0
    private var detected=0.0, presence=0.0, sung=0.0, lastRecovery = -10.0
    private var answer=GapResponse()
    private var preview=0.0, savedLive=false
    private var useRhythm=true
    private var backing:Int?
    private var backingUntil=0.0
    private var velocity=75
    private var voicePreview=false
    private var scaleIndex=1
    private let widths=[310.0,488.0,596.0,720.0]
    private let practice=[48,50,52,53,55,57,59,60,59,57,55,53,52,50,48,0,60,62,64,65,67,69,71,72,71,69,67,65,64,62,60,0,60,61,62,63,64,65,66,67,68,69,70,71,72,0,0,0]

    func applicationDidFinishLaunching(_ notification:Notification) {
        NSApp.setActivationPolicy(.accessory)
        SinglePet.replaceLegacy { [weak self] count in self?.startPet(replaced:count) }
    }
    func applicationShouldHandleReopen(_ sender:NSApplication, hasVisibleWindows flag:Bool)->Bool {
        revealPet()
        return true
    }
    @objc private func revealPet(){dock?.refresh();dock?.reveal()}
    private func startPet(replaced:Int) {
        DistributedNotificationCenter.default().addObserver(self,selector:#selector(revealExisting(_:)),name:SinglePet.reveal,object:nil)
        #if !LOCAL_YU01
        for id in SinglePet.prior {
            guard let previous=UserDefaults(suiteName:id) else{continue}
            for key in ["chibi","monitor","sing","scale","origin","fingering","heardFirstTest","playEach",Timbre.settingsKey] where defaults.object(forKey:key)==nil {
                if key==Timbre.settingsKey && defaults.object(forKey:HumStyle.key) != nil {continue}
                if let v=previous.object(forKey:key){defaults.set(v,forKey:key)}
            }
        }
        #endif
        stage.chibi=defaults.bool(forKey:"chibi")
        useRhythm = !defaults.bool(forKey:"playEach")
        defaults.register(defaults:["installedPiano":true,"scale":1,"fingering":true,"monitor":true,"sing":false])
        stage.keysOn=defaults.bool(forKey:"monitor")
        defaults.removeObject(forKey:Timbre.settingsKey)
        stage.voiceOn=defaults.bool(forKey:"sing") && PetLocal.hummingInstalled(speechVoice)
        scaleIndex=min(3,max(0,defaults.integer(forKey:"scale")))
        stage.showFingers=defaults.bool(forKey:"fingering")
        let initialStyle = defaults.string(forKey: PianoCharacter.settingsKey)
            .flatMap(PianoCharacter.Style.init(rawValue:)) ?? .lively
        selectCharacter(initialStyle, persist: false)
        panel=NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.title="鲸鱼娘 · 潮汐琴房 \(appVersion) · Dafeiyu MCP"+(replaced>0 ? " · 已收起旧版 × \(replaced)":"");panel.isFloatingPanel=true;panel.level = .floating
        panel.isReleasedWhenClosed=false;panel.hidesOnDeactivate=false
        panel.isOpaque=false;panel.backgroundColor = .clear;panel.hasShadow=false
        panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        view.app=self
        panel.contentView=view
        dock=WindowDock(panel,prefs:defaults,width:widths[scaleIndex])
        dock.enableDesktopLife(idle:{[weak self] in
            guard let self else{return false}
            let quietFollow=self.mode == .live && (self.lastAudio==0 || clock-self.lastAudio>3) &&
                self.stage.note==nil && self.stage.intensity<0.008 && self.stage.meter<0.001
            return (self.mode == .ready || self.mode == .soloReady || self.mode == .failed || quietFollow) &&
                self.preview==0 && !self.touching && self.speech==nil && self.performance==nil &&
                self.desk?.busy != true && self.savedWaiting==nil
        },skin:{[weak self] in self?.stage.chibi ?? false})
        panel.orderFrontRegardless()
        bar=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        bar.button?.image=NSImage(systemSymbolName:"pianokeys",accessibilityDescription:"鲸鱼娘")
        if bar.button?.image==nil {bar.button?.title="鲸"}
        bar.button?.toolTip="鲸鱼娘 · 潮汐琴房"
        menu.delegate=self
        bar.menu=menu
        refreshMenu()
        setRefresh(solo:false)
        // An idle launch must not open optional audio files or start an audio engine.
        // Explicit play/follow/demo and touch paths initialise sound as needed.
        let args=CommandLine.arguments
        if args.contains("--mcp-session") || defaults.bool(forKey:"allowLocalMCP") {
            setControl(true,persist:false)
        }
        if args.contains("--voice-settings"),PetLocal.root != nil {
            DispatchQueue.main.async { [weak self] in self?.configureVoice() }
            return
        }
        if let i=args.firstIndex(of:"--song"), args.indices.contains(i+1), let song=library.first(where:{$0.id==args[i+1]}) {startSong(song)}
        else if args.contains("--demo"){beginDemo()}
        // First launch is idle; follow and wake require an explicit action.
    }
    private func setRefresh(solo:Bool) {
        timer?.invalidate()
        timer=Timer(timeInterval:1.0/(solo ? 60:40),target:self,selector:#selector(tick),userInfo:nil,repeats:true)
        timer.tolerance=solo ? 0.0008:0.003
        RunLoop.main.add(timer,forMode:.common)
    }
    private func selectCharacter(_ style: PianoCharacter.Style, persist: Bool) {
        let wasEnabled = character.style != .written
        character.select(style)
        if persist { defaults.set(style.rawValue, forKey: PianoCharacter.settingsKey) }
        if style == .written {
            appMeter.stop()
        } else if !persist || !wasEnabled {
            appMeter.start { [weak self] reading in
                self?.character.observe(cpu: reading.cpu, memory: reading.memory, at: clock)
            }
        }
        updateCharacter(clock, frame: mode == .score ? max(0, previousSample) : nil, force: true)
        view.needsDisplay = true
    }
    private func updateCharacter(_ t: Double, frame: Int?, force: Bool = false) {
        if character.style == .written && !force { return }
        character.advance(at: t, scoreFrame: frame)
        let touch = character.touch
        let playing = frame != nil || stage.note != nil || t - lastVisual < 0.4
        stage.breathing = touch.enabled ? -touch.breath(at: touch.anchor) : nil
        stage.heartbeat = touch.enabled && playing ? touch.heartbeat(at: touch.anchor) : 0
        // Meter reads never run on the audio thread. Publish before a strike,
        // even while the view is occluded or a decorative frame was skipped.
        if force || playing || mode == .live || mode == .demo || touching || preview > 0 {
            piano?.setTouch(touch)
        }
    }
    @objc private func revealExisting(_ notification:Notification) { revealPet() }
    private func cancel(preserveQueue:Bool=false,preserveShow:Bool=false) {
        if !preserveShow {stopShow()}
        cancelSavedWait()
        endSpeech("stopped",restore:false)
        if !preserveQueue {removePending()}
        endPlayback("stopped")
        history.set(followID,"superseded")
        followID=nil
        serial+=1
        if mode == .score {
            performance?.playhead(nil)
            piano?.stopScore()
            audit?.finish(completed:previousSample >= (solo?.motion.timeline.end ?? Int.max))
            audit=nil;solo=nil;currentSong=nil;performance=nil
            stage.keysOn=savedKeys
            resumeAfterScore=false
            setRefresh(solo:false)
        }
        mode = .ready;stage.listening=false;stage.busy=false
        stage.status="跟弹";stage.detail="";stage.meter=0
        touching=false;release=0;latest=nil
        stage.reset(clock)
        detected=0;presence=0;sung=0;stage.intensity=0;answer=GapResponse();preview=0
        backing=nil;backingUntil=0;stage.bpm=nil;stage.lastBeat = -10;velocity=75;voicePreview=false
        piano?.update(nil)
        io.async { [grab] in grab.stop() }
    }
    func toggle(){if mode == .score {finishSong()} else if mode == .live || mode == .opening {cancel()} else {begin()}}
    private func begin(requestID:String?=nil){
        cancel()
        configureSound()
        followID=requestID
        let session=serial
        mode = .opening;stage.busy=true;stage.status="连接"
        stage.detail="等待授权"
        io.async { [weak self,grab] in
            let tracker=MelodyTracker(),climax=ClimaxTracker(),vocal=VocalGate(),rhythm=Accompaniment()
            do {
                try grab.start { [weak self] samples,rate in
                    let prob=vocal.push(samples,sampleRate:rate), melodyVoice=vocal.singing
                    let frames=tracker.push(samples,sampleRate:rate)
                    guard let f=frames.last else{return}
                    let intensity=frames.map{climax.push($0)}.last ?? 0
                    var event:PianoEvent?, pulse=false
                    for frame in frames {
                        if let e=rhythm.push(frame,voice:prob){event=e}
                        pulse = pulse || rhythm.onBeat
                    }
                    let beat=event, bpm=rhythm.bpm, hit=pulse
                    let level=frames.map(\.level).max() ?? 0
                    let stamp=clock
                    DispatchQueue.main.async { [weak self] in
                        guard let self,self.serial==session,self.mode == .live,clock-stamp<0.18 else{return}
                        self.lastInput=stamp;self.detected=intensity
                        self.presence=prob;self.sung=melodyVoice
                        self.stage.meter=max(level,self.stage.meter*0.88)
                        if level>0.00075 {self.lastAudio=stamp}
                        if self.useRhythm {
                            self.stage.bpm=bpm
                            if hit {self.stage.lastBeat=stamp;self.view.needsDisplay=true}
                        }
                        self.latest=f.midi
                        if let e=beat, self.useRhythm && !self.touching && stamp>self.release {
                            self.backing=e.midi
                            self.backingUntil=stamp+e.duration
                            self.velocity=e.velocity
                            self.stage.play(e.midi,stamp,rhythmic:true)
                            self.lastVisual=stamp
                        } else if !self.useRhythm {
                            self.velocity=min(88,56+Int(min(1,f.level*5)*30))
                        }

                    }
                }
                DispatchQueue.main.async {
                    guard let self,self.serial==session else{return}
                    self.history.set(self.followID,"completed")
                    self.followID=nil
                    self.mode = .live;self.stage.busy=false;self.stage.listening=true
                    self.stage.status=self.useRhythm ? "伴奏":"跟弹";self.stage.detail="等待声音";self.lastInput=clock;self.lastAudio=0
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self,self.serial==session else{return}
                    self.mode = .failed;self.stage.busy=false;self.stage.status="重试"
                    self.stage.detail="检查权限";self.lastError=error.localizedDescription
                    if let id=self.followID {
                        self.history.set(id,"failed",PetCommand.Failure(id,"follow_unavailable","系统音频未连接，请在桌宠中检查权限。").json)
                        self.followID=nil
                    } else {self.help()}
                }
            }
        }
    }
    func changeSkin(){
        stage.chibi.toggle();defaults.set(stage.chibi,forKey:"chibi")
        view.needsDisplay=true
    }
    func audition(){
        if preview>0 {if savedLive {begin()} else {cancel()};return}
        let resume=shouldResume
        cancel();savedLive=resume;preview=clock
        stage.status="试听";lastStep = -1
        if !stage.keysOn && !stage.voiceOn {stage.keysOn=true;stage.voiceOn=PetLocal.hummingInstalled(speechVoice)}
        configureSound()
    }
    private func beginDemo(){
        cancel();mode = .demo;demoStart=clock;lastStep = -1
        stage.status="演示"
        configureSound()
    }
    private var shouldResume:Bool {
        (speech != nil && resumeSpeech == .live) || mode == .live || mode == .opening || (mode == .score && resumeAfterScore) || (preview>0 && savedLive)
    }
    private func startSong(_ song:ScoreSong,requestID:String?=nil,duet:Performance?=nil,fromQueue:Bool=false,preserveShow:Bool=false) {
        let resume=shouldResume
        let initial=stage.scorePose ?? stage.hands(clock)
        endPlayback("superseded")
        cancel(preserveQueue:fromQueue,preserveShow:preserveShow || fromQueue)
        savedKeys=stage.keysOn
        stage.keysOn=true
        configureSound()
        let timeline=ScoreTimeline(song)
        let plan=ScoreMotion(timeline,initial:initial)
        updateCharacter(clock, frame: 0)
        guard piano?.startScore(timeline,stream:duet?.stream)==true else {
            removePending()
            stage.keysOn=savedKeys
            if resume {begin()} else {stage.status="重试";stage.detail="钢琴不可用"}
            return
        }
        resumeAfterScore=resume
        performance=duet
        duet?.playhead(0)
        stage.scoreMouth=duet==nil ? nil:0
        playbackID=requestID ?? UUID().uuidString
        mode = .score; currentSong=song
        previousSample = -1; lastProgress=clock
        solo=ScoreCursor(plan)
        stage.status="预备";stage.detail=duet != nil ? "弹唱":(song.id=="canon" ? "D大调卡农":song.title)
        stage.listening=false;stage.output=0
        if auditNext {
            auditNext=false
            audit=SoloAudit(song.id,plan:plan,instrument:piano?.title ?? "")
        }
        solo?.present(0,on:stage)
        setRefresh(solo:true)
        view.needsDisplay=true
    }
    private func endPlayback(_ reason:String) {
        guard let id=playbackID else{return}
        let error=reason=="failed" ? PetCommand.Failure(id,"audio_interrupted","独奏音频已中断").json:nil
        history.set(id,reason,error)
        lastPlayback=["playback_id":id,"phase":reason,"error":error as Any? ?? NSNull()]
        playbackID=nil
    }
    private func removePending(where match:(PendingPlayback)->Bool={_ in true}) {
        guard !pending.isEmpty else{return}
        pending.removeAll { item in
            guard match(item) else{return false}
            history.set(item.id,"cancelled")
            return true
        }
    }
    private func finishSong(_ reason:String="stopped") {
        guard mode == .score else {return}
        endPlayback(reason)
        if (reason=="completed" || reason=="skipped"), !pending.isEmpty {
            let next=pending.removeFirst()
            startSong(next.song,requestID:next.id,duet:next.duet,fromQueue:true)
            if playbackID==next.id {history.set(next.id,"accepted")}
            else {history.set(next.id,"failed",PetCommand.Failure(next.id,"piano_unavailable","接播未能启动").json)}
            return
        }
        if showMode != nil && (reason=="completed" || reason=="skipped") {cancel(preserveShow:true)}
        else if resumeAfterScore {begin()} else {cancel()}
        view.needsDisplay=true
    }
    // Read at draw time, even after delayed UI ticks. Never schedule notes here.
    func presentScore() {
        guard mode == .score,let frame=piano?.scoreFrame else {return}
        advanceScore(frame)
        if let solo {audit?.observe(solo.frame,stage:stage,peak:piano?.peak ?? 0)}
    }
    private func advanceScore(_ frame:Int) {
        solo?.present(frame,on:stage)
        if let performance {
            stage.scoreMouth=performance.mouth(at:frame)
            stage.detail=performance.caption(at:frame)
        }
    }
    private func tickScore(_ t:Double) {
        guard let solo else {finishSong("failed");return}
        if let frame=piano?.scoreFrame, frame>previousSample {
            previousSample=frame; lastProgress=t
            performance?.playhead(frame)
            if frame>=solo.motion.timeline.end {finishSong("completed");return}
            if frame>=solo.motion.timeline.strikes[0].contact && (stage.status=="预备" || stage.status=="缓冲") {
                stage.status=performance==nil ? "演奏":"弹唱"
                history.set(playbackID,"in_progress")
            }
        }
        if let track=performance,track.buffering,previousSample>=track.stream.available {
            stage.status="缓冲"
            stage.scoreMouth=0
            lastProgress=t
        }
        if piano?.running != true || t-lastProgress>2 {
            let resume=resumeAfterScore
            finishSong("failed")
            if !resume {stage.status="重试";stage.detail="音频中断"}
            return
        }
        updateCharacter(t, frame: max(0, previousSample))
        stage.output=max(piano?.peak ?? 0,stage.output*0.9)
        let heldInterval = performance == nil ? 0.045 : 0.028
        if canDraw && (t-lastDraw >= heldInterval || solo.needsMotionFrame(previousSample, on: stage)) {
            redraw(t)
        }
    }
    func manual(_ m:Int?){
        if speech != nil {endSpeech("stopped")}
        if mode == .score {cancel()}
        if m != nil && piano == nil {configureSound()}
        if !touching {stage.reset(clock);velocity=78;backing=nil}
        touching=true;release=clock+0.155
        setKey(m,clock)
    }
    func endManual(){
        guard touching else{return}
        touching=false;release=max(release,clock+0.04)
    }
    private func setKey(_ m:Int?,_ t:Double){
        if m != stage.note {stage.play(m,t);lastVisual=t}
    }
    @objc private func tick(){
        defer {if controlListener != nil {publishStatus()}}
        let t=clock
        if mode == .score {tickScore(t);return}
        if tickSavedOrShow() {return}
        updateCharacter(t, frame: nil)
        if let speech {
            speech.sample()
            stage.scoreMouth=speech.mouth
            stage.output=speech.mouth
            if canDraw {redraw(t)}
            return
        }
        if mode == .live {
            if t-lastInput>0.25 {latest=nil;sung=0;presence=0;stage.meter=0;detected=0;stage.bpm=nil}
            if t-lastInput>3 {stage.detail="检查音频权限"}
            else if lastAudio==0 || t-lastAudio>1.2 {stage.detail="等待声音"}
            else if useRhythm {stage.detail=stage.bpm.map{"\($0) BPM"} ?? "辨拍中"}
            else {stage.detail=""}
        }
        if !touching && t>=release {
            if release>0 {release=0;stage.reset(t);lastStep = -1}
            if preview>0 {
                let elapsed=t-preview
                if elapsed >= (voicePreview ? 1.45:3.5) {if savedLive {begin()} else {cancel()};return}
                let idx=Int(elapsed/0.6)
                if !voicePreview && lastStep != idx {
                    lastStep=idx
                    let keys:[Int?]=[60,64,67,nil,nil,nil]
                    velocity=[49,61,76,81,68,54][idx]
                    setKey(keys[idx],t)
                }
                detected=0
            } else if mode == .demo {
                let idx=min(practice.count-1,Int((t-demoStart).truncatingRemainder(dividingBy:16.10)/0.32))
                detected=0
                if lastStep != idx {
                    lastStep=idx
                    setKey(practice[idx]==0 ? nil:practice[idx],t)
                }
            } else if stage.note==nil || t-lastVisual>=0.093 {
                if t>backingUntil || t-lastInput>0.25 {backing=nil}
                let next=useRhythm ? backing:latest
                setKey(mode == .live ? next:nil,t)
            }
        }
        if t-lastVisual>1.55 && lastVisual>0 && stage.note==nil {stage.reset(t);lastVisual=0}
        if let piano, (stage.keysOn || stage.voiceOn), !piano.running, t-lastRecovery>1 {
            lastRecovery=t;configureSound()
        }
        let played=stage.contact(t)
        let live=mode == .live
        let answerNow=answer.push(t,audible:live && lastAudio>0 && t-lastAudio<0.14,
                                  presence:presence,pitch:latest,accent:detected,
                                  enabled:live && stage.voiceOn && !touching && release==0,singing:sung)
        var vowel=answerNow.key
        var level=answerNow.strength
        // Audition and practice demonstrate a response AFTER playing stops.
        if !live && stage.voiceOn && !touching && release==0 {
            let age=preview>0 ? t-preview-(voicePreview ? 0.10:2.26) : (mode == .demo ? (t-demoStart).truncatingRemainder(dividingBy:16.10)-14.85:-1)
            if age>=0 && age<1.05 {
                vowel=voicePreview ? 63 : (preview>0 ? 67:60)
                level=0.90*min(1,age/0.13,(1.05-age)/0.24)
            }
        }
        if live && vowel != nil {stage.detail="轻哼"} else if live && sung>=0.18 && stage.bpm==nil {stage.detail="听歌声"}
        stage.intensity=mix(stage.intensity,level,level>stage.intensity ? 0.34:0.45)
        if stage.intensity<0.008 {stage.intensity=0}
        piano?.follow(played,keys:stage.keysOn,vowel:vowel,level:level,velocity:velocity)
        stage.output=max(piano?.peak ?? 0,stage.output*0.91)
        // Keep the audio, follow and input clocks independent of idle animation.
        if canDraw && (stage.note != nil || t-stage.lastBeat<0.22 || t-lastVisual<0.4
                       || stage.intensity>0 || t-lastDraw>0.112 || t-stage.forceBlink<0.23
                       || stage.blinkAmount(t)>0 || stage.blinkAmount(lastDraw)>0) {
            redraw(t)
        }
    }
    func menuWillOpen(_ menu:NSMenu){dock?.menuOpened()}
    func menuDidClose(_ menu:NSMenu){dock?.menuClosed()}
    private var canDraw: Bool { panel.isVisible && panel.occlusionState.contains(.visible) }
    private func redraw(_ t: Double) {
        updateHitRegion()
        lastDraw=t
        view.needsDisplay=true
    }
    private func updateHitRegion() {
        // Permit pointer events to reach windows behind the transparent corners.
        if dock.autonomous {panel.ignoresMouseEvents=true;return}
        let ptInPanel=panel.mouseLocationOutsideOfEventStream
        let p=view.convert(ptInPanel,from:nil)
        let x=abs(p.x/view.ratio-360),y=p.y/view.ratio
        let transparent=x>323 || y>530 || (y>Keys.top && (x>323*Keys.scale || Keys.layoutPoint(pt(x,y)).y>530)) || (y<385 && x>(y<90 ? 150: y<195 ? 218:300))
        if !touching && !dock.dragging && panel.ignoresMouseEvents != transparent && NSEvent.pressedMouseButtons==0 {
            panel.ignoresMouseEvents=transparent
        }
    }
    private func configureSound(){
        stage.closedHum=true
        guard stage.keysOn || stage.voiceOn else {piano?.stop();return}
        do {
            if piano==nil {piano=PianoMonitor(preferInstalled:defaults.bool(forKey:"installedPiano"))}
            try piano?.prepare()
            piano?.setTouch(character.touch)
        } catch {
            stage.keysOn=false;stage.voiceOn=false
            if applyingControl {return}
            let alert=NSAlert()
            alert.messageText="暂时无法播放琴声或哼唱"
            alert.informativeText=error.localizedDescription
            alert.runModal()
        }
    }
    func switchSound(keys:Bool){
        let wasSilent = !stage.keysOn && !stage.voiceOn
        if mode == .score && keys {finishSong();stage.keysOn=false}
        else if keys {stage.keysOn.toggle()}
        else {
            if !stage.voiceOn && !PetLocal.hummingInstalled(speechVoice) {stage.detail="缺少本机哼唱采样，请检查语音能力";return}
            stage.voiceOn.toggle();stage.intensity=0
        }
        configureSound()
        defaults.set(stage.keysOn,forKey:"monitor")
        defaults.set(stage.voiceOn,forKey:"sing")
        if wasSilent && mode == .live {begin()}
        view.needsDisplay=true
    }
    private func applyTimbre(_ timbre:Timbre?) {
        if mode == .score {finishSong()}
        if let t=timbre,let data=try? JSONEncoder().encode(t) {
            defaults.set(data,forKey:Timbre.settingsKey)
            defaults.set(data,forKey:Timbre.savedKey)
        } else {
            if let data=defaults.data(forKey:Timbre.settingsKey) {defaults.set(data,forKey:Timbre.savedKey)}
            defaults.removeObject(forKey:Timbre.settingsKey)
        }
        piano?.stop();piano=nil
        stage.voiceOn=PetLocal.hummingInstalled(speechVoice)
        if stage.voiceOn {defaults.set(true,forKey:"sing")}
        configureSound()
        if mode == .live {begin()}
    }
    private func chooseVoice(_ style:HumStyle) {
        let resume=shouldResume
        cancel()
        defaults.set(style.rawValue,forKey:HumStyle.key)
        applyTimbre(nil)
        savedLive=resume
        voicePreview=true;preview=clock
        stage.status="试听";stage.detail=style.title
    }
    private func importTimbre(){
        let panel=NSOpenPanel()
        panel.title="导入参考人声"
        panel.message="选取有权使用的清唱或说话录音，建议 5–15 秒。只分析前 30 秒，保存音色参数。伴奏也会影响音色。"
        panel.allowedContentTypes=[.audio];panel.allowsMultipleSelection=false
        panel.prompt="提取音色"
        NSApp.activate(ignoringOtherApps:true)
        guard panel.runModal() == .OK,let url=panel.url else {return}
        do {
            let t=try Timbre.learn(url)
            applyTimbre(t)
            let a=NSAlert()
            a.messageText="已换用参考音色"
            a.informativeText="你可以从右键菜单试听「指法与收尾哼唱演示」，或切回「大肥鱼」。哼唱只参考音色，不复读歌词。"
            a.runModal()
        } catch {
            let a=NSAlert()
            a.messageText="未能导入人声，已保留原音色"
            a.informativeText=error.localizedDescription
            a.runModal()
        }
    }
    func menuNeedsUpdate(_ menu:NSMenu){refreshMenu()}
    func refreshMenu(){
        menu.removeAllItems()
        func row(_ target:NSMenu,_ title:String,_ tag:Int,_ selected:Bool=false,_ enabled:Bool=true,_ payload:Any?=nil) -> NSMenuItem {
            let item=target.addItem(withTitle:title,action:#selector(act(_:)),keyEquivalent:"")
            item.target=self;item.tag=tag;item.state=selected ? .on:.off;item.isEnabled=enabled;item.representedObject=payload
            return item
        }
        func section(_ target:NSMenu,_ title:String) -> NSMenu {
            let sub=NSMenu();sub.autoenablesItems=false
            target.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu=sub;return sub
        }
        func label(_ target:NSMenu,_ title:String) {
            let item=target.addItem(withTitle:title,action:nil,keyEquivalent:"");item.isEnabled=false
        }
        menu.autoenablesItems=false
        // Three actions, four settings groups. One destination per function.
        let active=mode == .score || showMode != nil || savedWaiting != nil || mode == .live || mode == .opening || preview>0 || mode == .demo
        if active {
            _=row(menu,"停止 / 暂停",233)
            if mode == .score || savedWaiting != nil {_=row(menu,"下一首",236,false,true,playbackID ?? savedWaiting?.request)}
        } else {_=row(menu,"跟随系统音乐",1)}
        let play=section(menu,"点歌与演出")
        let built=section(play,"内置曲库 · \(library.count) 首")
        var shown=Set<String>()
        for group in ScoreLibrary.groups {
            let entries=group.ids.compactMap {id in library.first{$0.id==id}}.filter{shown.insert($0.id).inserted}
            guard !entries.isEmpty else{continue}
            let target=group.name.isEmpty ? built:section(built,group.name+" · \(entries.count)")
            for song in entries {
                let item=row(target,song.menuTitle,100,currentSong?.id==song.id,true,song.id);item.toolTip=song.edition
            }
        }
        let remaining=library.filter{!shown.contains($0.id)}
        if !remaining.isEmpty {
            let more=section(built,"更多曲目 · \(remaining.count)")
            for song in remaining {_=row(more,song.menuTitle,100,currentSong?.id==song.id,true,song.id)}
        }
        let collection=section(play,"我的乐谱 · \(savedScores.entries.count) 首")
        if savedScores.entries.isEmpty {label(collection,"从 MCP 导入曲谱后自动收藏")}
        for entry in savedScores.listed {
            let title=entry.score.song(entry.id).title+(entry.score.pianoOnly ? " · 钢琴":" · 弹唱")
            _=row(collection,title,234,false,true,entry.id)
        }
        play.addItem(.separator())
        for (title,tag,kind) in [("随机演出（连续）",230,"mixed"),("随机钢琴",231,"piano"),("随机弹唱",232,"vocal")]{
            _=row(play,title,tag,showMode==kind)
        }
        if !pending.isEmpty {
            let queue=section(play,"待播 · \(pending.count) 首")
            for (i,item) in pending.enumerated(){label(queue,"\(i+1)  "+item.song.title)}
            _=row(queue,"清空待播",202,false,true,playbackID)
        }

        let follow=section(menu,"演奏设置")
        _=row(follow,"择拍伴奏",15,useRhythm)
        _=row(follow,"旋律跟弹",16,!useRhythm)
        follow.addItem(.separator())
        _=row(follow,"钢琴声",3,stage.keysOn)
        _=row(follow,"歌声空隙与曲终轻哼",9,stage.voiceOn)
        _=row(follow,"显示音名和指法",4,stage.showFingers)
        let choices=section(follow,"钢琴音色 · "+(piano?.title ?? "本机优先"))
        let useLocal=defaults.bool(forKey:"installedPiano")
        _=row(choices,"本机 Logic Yamaha 优先",18,useLocal)
        _=row(choices,"内置 Yamaha C5",17,!useLocal)
        let styles=section(follow,"演奏性格 · "+character.style.title)
        let touch=character.touch
        if touch.enabled {
            label(styles,"心跳 \(Int(touch.heartBPM.rounded())) 次/分 · 呼吸 \(Int(touch.breathsPerMinute.rounded())) 次/分")
            styles.addItem(.separator())
        }
        for style in PianoCharacter.Style.allCases {_=row(styles,style.title+" · "+style.description,220,style==character.style,true,style.rawValue)}
        let demo=section(follow,"试听与演示")
        _=row(demo,PetLocal.hummingInstalled(speechVoice) ? "试听琴声与哼唱":"试听琴声 · 哼唱尚未安装",12,preview>0)
        _=row(demo,"指法与收尾演示",2,mode == .demo)

        let talk=section(menu,"语音与 AI")
        if PetLocal.canPrepare {
            for (i,voice) in PetCommand.speechVoices.enumerated(){_=row(talk,(i==0 ? "鱼鱼酱":"鱼鱼姐")+(PetSpeech.installed(voice) ? "":" · 未安装"),212+i,voice==speechVoice,PetSpeech.installed(voice) && speech==nil)}
            _=row(talk,"试听当前声线",214,false,PetSpeech.installed(speechVoice) && speech==nil && mode != .score)
            if speech != nil {_=row(talk,"停止说话",211)}
            talk.addItem(.separator())
            _=row(talk,desk?.wakeTitle ?? "喊「大肥鱼」唤醒",217,desk?.enabled==true)
            _=row(talk,"语音与 API 设置…",215,false,desk?.busy != true)
            if desk?.busy==true {_=row(talk,"取消语音请求",210)}
            if let error=desk?.lastError,!error.isEmpty {label(talk,"提示 · "+String(error.prefix(40)))}
            label(talk,"说话："+(PetSpeech.installed(speechVoice) ? "文件就绪":"缺少所选音色/依赖"))
            label(talk,"哼唱："+(PetLocal.hummingInstalled(speechVoice) ? "本机采样就绪":"缺少本机采样"))
            label(talk,"歌声："+(PetLocal.singingInstalled(speechVoice) ? "实验性短谱可试":"实验性能力待安装"))
            label(talk,localAPI.running ? "本机 API 已连接":"本机 API 未连接")
        }
        _=row(talk,controlError ? "MCP 控制 · 重试":"允许本机 MCP 控制",47,controlListener != nil)
        _=row(talk,"检查 / 安装语音能力…",235,false,true)

        let appearance=section(menu,"外观与位置")
        _=row(appearance,"二次元",13,!stage.chibi)
        _=row(appearance,"Q 版",14,stage.chibi)
        let size=section(appearance,"桌宠大小")
        for (i,title) in ["迷你","标准","大","特大"].enumerated(){_=row(size,title,20+i,i==scaleIndex)}
        let edges=section(appearance,"边缘吸附")
        let options=dock.options
        _=row(edges,"松手时吸附",40,options.enabled)
        for (i,d) in DockOptions.distances.enumerated(){_=row(edges,"吸附距离 \(d) 点",41+i,d==options.distance)}
        for (i,m) in DockOptions.margins.enumerated(){_=row(edges,"边缘留白 \(m) 点",44+i,m==options.margin)}
        _=row(edges,"空闲藏身与游走",238,dock.lifeEnabled)
        _=row(edges,"现在藏到边缘",239)
        _=row(edges,"立即预览探头动作",240)
        label(edges,dock.lifeSummary)
        _=row(appearance,dock.logicallyVisible ? "隐藏桌宠":"显示桌宠",5)
        _=row(appearance,"移回右下角",6)
        menu.addItem(.separator())
        _=row(menu,"使用说明与权限…",7)
        _=row(menu,"退出大肥鱼",8)
    }
    private func configureVoice(){
        voiceDesk().configure(controlEnabled:controlListener != nil,enableControl:{
            self.setControl(true,persist:true)
            return self.controlListener != nil
        })
    }
    @objc private func act(_ item:NSMenuItem) {
        switch item.tag {
        case 230...232:
            if let command=try? PetCommand(name:"start_random_show",arguments:["mode":["mixed","piano","vocal"][item.tag-230]]) {_=apply(command)}
        case 233:
            if mode == .live || mode == .opening {cancel()} else if let command=try? PetCommand(name:"stop_playback",arguments:[:]) {_=apply(command)}
        case 235:
            do {
                let root=try PetLocal.prepareRuntime()
                let url=root.appendingPathComponent("Installer/安装歌声能力.command")
                guard FileManager.default.isExecutableFile(atPath:url.path),NSWorkspace.shared.open(url) else{throw CocoaError(.fileNoSuchFile)}
            } catch {
                let alert=NSAlert();alert.messageText="可选语音安装器暂不可用"
                alert.informativeText="当前应用缺少合法安装器资源或本机运行目录不可写。基本钢琴仍可离线使用；请从完整安装来源补齐配套资源。"
                alert.runModal()
            }
        case 236:
            guard let expected=item.representedObject as? String,expected==(playbackID ?? savedWaiting?.request) else{return}
            if let command=try? PetCommand(name:"skip_playback",arguments:[:]) {_=apply(command)}
        case 234:
            if let id=item.representedObject as? String,let command=try? PetCommand(name:"play_saved_score",arguments:["library_id":id]) {_=apply(command)}
        case 100:
            if let id=item.representedObject as? String,let song=library.first(where:{$0.id==id}) {startSong(song)}
        case 199:if mode == .score {finishSong()}
        case 210:desk?.abandon()
        case 220:
            if let name = item.representedObject as? String, let style = PianoCharacter.Style(rawValue: name) {
                selectCharacter(style, persist: true)
                if controlListener != nil { publishStatus() }
            }
        case 215,217:
            let voice=voiceDesk()
            if item.tag==217 && voice.enabled {
                voice.toggleWake()
            } else {
                configureVoice()
            }
        case 211...214:
            let command:PetCommand?
            if item.tag==211 {command=try? PetCommand(name:"stop_speaking",arguments:[:])}
            else if item.tag==214 {command=try? PetCommand(name:"speak_text",arguments:["text":"你好呀，我是大肥鱼。今天想听什么曲子？"])}
            else {command=try? PetCommand(name:"set_speech_voice",arguments:["voice":PetCommand.speechVoices[item.tag-212]])}
            if let command,let error=apply(command)["error"] as? PetJSON {
                let note=NSAlert()
                note.messageText=error["message"] as? String ?? "语音未就绪"
                note.runModal()
            }
        case 201,202:
            guard let expected=item.representedObject as? String, expected==playbackID else{return}
            if item.tag==201 {finishSong("skipped")} else {removePending()}
        case 1:toggle()
        case 2:if mode == .demo {cancel()} else {beginDemo()}
        case 3:switchSound(keys:true)
        case 9:switchSound(keys:false)
        case 15,16:
            useRhythm=item.tag==15
            defaults.set(!useRhythm,forKey:"playEach")
            begin()
        case 17,18:
            let local=item.tag==18
            guard local != defaults.bool(forKey:"installedPiano") else {return}
            defaults.set(local,forKey:"installedPiano")
            if mode == .score {finishSong()}
            piano?.stop();piano=nil
            configureSound()
            if mode == .live {begin()}
        case 12:audition()
        case 13:if stage.chibi {changeSkin()}
        case 14:if !stage.chibi {changeSkin()}
        case 10:importTimbre()
        case 11:if let t=Timbre.saved {applyTimbre(t)}
        case 30...33:if HumStyle.allCases.indices.contains(item.tag-30){chooseVoice(HumStyle.allCases[item.tag-30])}
        case 4:stage.showFingers.toggle();defaults.set(stage.showFingers,forKey:"fingering")
        case 5:if dock.logicallyVisible {dock.hideAll()} else {revealPet()}
        case 238:dock.setLifeEnabled(!dock.lifeEnabled)
        case 239:DispatchQueue.main.asyncAfter(deadline:.now()+0.3){[weak self] in self?.dock.tuck(force:true)}
        case 240:DispatchQueue.main.asyncAfter(deadline:.now()+0.3){[weak self] in self?.dock.previewLife()}
        case 6:dock.reset();panel.orderFrontRegardless()
        case 7:help()
        case 8:NSApp.terminate(nil)
        case 20...23:scaleIndex=item.tag-20;defaults.set(scaleIndex,forKey:"scale");dock.resize(widths[scaleIndex])
        case 47:setControl(controlListener==nil,persist:true)
        case 40...46:
            var options=dock.options
            if item.tag==40 {options.enabled.toggle()}
            else if item.tag<=43 {options.distance=DockOptions.distances[item.tag-41]}
            else {options.margin=DockOptions.margins[item.tag-44]}
            dock.configure(options)
        default:break
        }
    }
    private func help(){
        let a=NSAlert()
        a.messageText="鲸鱼娘  ·  潮汐琴房"
        let intro=mode == .failed ? lastError+"\n\n":""
        a.informativeText=intro+"""
        点「换装」切换二次元和 Q 版，点「试听」测试输出。点左下角跟弹或暂停，拖动角色移动。点琴键可试指，右键打开菜单。琴身两侧的「琴声」和「哼唱」可以单独开关。绿色表示已开启，金色表示正在轻哼。原唱时只弹琴，空隙或曲终才用识别到的歌声音高短哼。纯器乐和说话不会主动触发。人声回来就收声。

        右键「哼唱音色」可切换试听。点歌时先抬手预备，再触键发声。钢琴优先加载本机 Logic Yamaha，未找到时使用内置 Yamaha C5。择拍伴奏识别到节奏后显示每分钟拍数（BPM），琴键两侧的星星跟着闪。纯鼓点只打拍子，听到稳定音高才伴奏。右键「旋律跟弹」可逐音演奏。

        拖动角色靠近屏幕边缘，松手吸附。向内拖远即可解除。右键「边缘吸附」可关闭，或按窗口外框调整距离和留白。「移回右下角」可找回桌宠。

        从观众位置看，右手在画面左侧。1 指是拇指，5 指是小指。跟弹估计 C2 至 C6 范围内的单条主旋律，混音较复杂时可能跟到伴奏。

        「演奏性格」让心跳随其他应用的 CPU 占用调节重音，呼吸随内存占用调节乐句强弱和余响。每两秒在本机汇总一次。选「原谱」可关闭感应。

        右键「允许本机 MCP 控制」可让同一用户下的程序订阅状态、排队点歌、导入双手钢琴谱、切换跟弹、换装或设置表情。本机试听版还可导入带词乐谱弹唱。「待播」菜单可切歌和清空队列。关闭控制后清除临时曲谱和待播队列。

        跟弹仅在本机处理系统输出，不录屏、不使用麦克风，不存储跟弹输入。语音唤醒单独授权，开启后会使用麦克风。若播放时一直等不到声音，请在「隐私与安全性 → 屏幕与系统音频录制」允许鲸鱼娘录制系统音频，再退出并重新打开。
        """
        a.addButton(withTitle:"知道了")
        a.addButton(withTitle:"打开系统设置")
        NSApp.activate(ignoringOtherApps:true)
        if a.runModal() == .alertSecondButtonReturn,let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {NSWorkspace.shared.open(url)}
    }
    func applicationWillTerminate(_ notification:Notification){
        appMeter.stop()
        desk?.close();localAPI.stop();speech?.stop();speech=nil
        singingJob?.cancel();singingJob=nil
        SingingJob.shutdown()
        controlListener?.stop();controlListener=nil
        timer?.invalidate();piano?.stop();serial+=1
        io.sync { grab.stop() }
    }
}
// All controls converge here, on the app's main queue, including future hosts.
// Raw follow audio, input pitches and private preference contents stay local.
private extension WhaleApp {
    var appVersion:String {
        Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "development"
    }
    func setControl(_ enabled:Bool,persist:Bool) {
        controlError=false
        if !enabled {
            desk?.close(revoke:true);localAPI.stop();endSpeech("stopped")
            controlListener?.stop()
            controlListener=nil
            removePending()
            if let job=singingJob {discardPerformance(job.scoreID)}
            if let id=currentSong?.id, isAvailable(id) || temporaryPiano(id) {finishSong()}
            performances.removeAll()
            pianoScores.removeAll()
            renderedScores.removeAll()
            SingingJob.shutdown()
        } else if controlListener==nil {
            do {
                lastStamp=nil
                publishStatus()
                controlListener=try PetListener { [weak self] command in
                    guard let self, self.controlListener != nil else{
                        return PetCommand.Failure(command.id,"control_disabled","控制已关闭").response()
                    }
                    return self.apply(command)
                }
                _=try? PetLocal.prepareRuntime()
                localAPI.start()
                if PetLocal.root != nil,defaults.string(forKey:"wakeConsentV1") != nil {voiceDesk().restoreWake()}
            } catch {controlError=true}
        }
        if persist {defaults.set(controlListener != nil,forKey:"allowLocalMCP")}
        bar?.button?.toolTip=controlListener==nil ? "鲸鱼娘 · 潮汐琴房":"鲸鱼娘 · 本机 MCP 控制已开启"
    }

    private func stopShow() {showMode=nil;showSeen.removeAll();showFailed.removeAll()}
    private func cancelSavedWait() {
        guard let waiting=savedWaiting else{return}
        savedWaiting=nil
        preparationHintID=nil;caption.show("",seconds:0)
        history.set(waiting.request,"cancelled")
        if singingJob?.scoreID==waiting.runtime {discardPerformance(waiting.runtime)}
    }
    private func prepareSaved(_ entry:SavedScores.Entry,requestID:String)->Bool {
        if entry.score.pianoOnly {
            startSong(entry.score.song("once-"+entry.id.prefix(48)),requestID:requestID,preserveShow:true)
            return playbackID==requestID
        }
        if let job=singingJob {discardPerformance(job.scoreID)}
        // Preparation slots are disposable; the private library is not.
        for key in Array(performances.keys)+Array(pianoScores.keys) where key != currentSong?.id && !pending.contains(where:{$0.song.id==key}) {discardPerformance(key)}
        let prepare="prepare-"+UUID().uuidString
        guard let command=try? PetCommand(name:"import_score",arguments:["score":entry.raw,"command_id":prepare]) else{return false}
        history.start(command)
        let reply=importScore(entry.score,id:prepare,digest:command.value)
        guard reply["ok"] as? Bool==true,let runtime=reply["score_id"] as? String else{return false}
        savedWaiting=(entry.id,runtime,prepare,requestID,speechVoice,ProcessInfo.processInfo.systemUptime)
        preparationHintID=nil
        // The user explicitly asked to play; keep preparation visible, without taking focus.
        if dock.tucked {dock.reveal()}
        stage.status="准备弹唱";stage.detail="正在准备声线"
        if canDraw {redraw(clock)}
        return true
    }
    private func tickSavedOrShow()->Bool {
        if let waiting=savedWaiting {
            if let duet=performances[waiting.runtime] {
                savedWaiting=nil
                preparationHintID=nil;caption.show("",seconds:0)
                startSong(duet.song,requestID:waiting.request,duet:duet,preserveShow:true)
                if playbackID==waiting.request {history.set(waiting.request,"accepted")} else {history.set(waiting.request,"failed");showFailed.insert(waiting.library)}
            } else if history[waiting.prepare]?.phase=="failed" {
                savedWaiting=nil;preparationHintID=nil;caption.show("歌声准备失败，可以停止后重试。",seconds:5);history.set(waiting.request,"failed",history[waiting.prepare]?.error)
                showFailed.insert(waiting.library);stage.status="重试";stage.detail="歌声准备失败"
                if canDraw {redraw(clock)}
            } else {
                // A model may spend minutes on an uncached full song. Redraw this branch:
                // returning before the app tick used to make the preparation state invisible.
                let elapsed=max(0,ProcessInfo.processInfo.systemUptime-waiting.started)
                let details=history[waiting.prepare]?.details ?? [:]
                let prepared=(details["prepared_ms"] as? Int ?? 0)/1000
                let total=(details["total_ms"] as? Int ?? 0)/1000
                let phase=details["generation_phase"] as? String
                stage.status="生成歌声"
                let fallback=prepared>0 && total>0 ? "已生成 \(prepared)/\(total)秒" : "已等待 \(Int(elapsed))秒"
                stage.detail=(details["generation_detail"] as? String) ?? fallback
                // Confirmed cache hit: no cold-generation hint. Legacy/no
                // telemetry keeps the existing elapsed+0.8s fallback behavior.
                if phase=="cache_hit" || phase=="done" || phase=="cancelled" {
                    if preparationHintID != nil {caption.show("",seconds:0);preparationHintID=nil}
                } else {
                    let estimatedMinute=(details["conversion_eta_ms"] as? Int).map{max(1,($0+59999)/60000)}
                    let hint=waiting.request+":"+(phase ?? "waiting")+(phase=="convert" ? ":"+(estimatedMinute.map(String.init) ?? "unknown"):"")
                    if (phase=="cache_miss" || elapsed>=0.8), preparationHintID != hint {
                        preparationHintID=hint
                        let message=details["generation_caption"] as? String ?? "这首歌需要准备声线哦，首次或换音色可能较久，可以随时停止。"
                        caption.show(message,seconds:7)
                    }
                }
                if canDraw {redraw(clock)}
            }
            return true
        }
        guard let show=showMode,speech==nil,preview==0,!touching,mode == .ready || mode == .soloReady else{return false}
        let built=show=="vocal" ? []:library
        let saved=savedScores.listed.filter{show=="mixed" || (show=="piano" && $0.score.pianoOnly) || (show=="vocal" && !$0.score.pianoOnly)}
        let ids=(built.map(\.id)+saved.map(\.id)).filter{!showFailed.contains($0)}
        guard !ids.isEmpty else {stopShow();stage.status="待奏";stage.detail="没有可用曲目";return false}
        let fresh=ids.filter{!showSeen.contains($0)}
        let choices=fresh.isEmpty ? ids.filter{$0 != showSeen.last}:fresh
        if fresh.isEmpty {showSeen=Array(showSeen.suffix(1))}
        let selected=(choices.randomElement() ?? ids[0]);showSeen.append(selected)
        let request="show-"+UUID().uuidString
        if let song=built.first(where:{$0.id==selected}) {startSong(song,requestID:request,preserveShow:true);if playbackID != request {showFailed.insert(selected)}}
        else if let entry=savedScores.entries[selected],!prepareSaved(entry,requestID:request) {showFailed.insert(selected)}
        return true
    }
    private func temporaryPiano(_ id:String)->Bool {
        pianoScores[id] != nil || id.hasPrefix("once-")
    }
    private func isAvailable(_ id:String)->Bool {
        performances[id] != nil || pianoScores[id] != nil
    }
    private func discardPerformance(_ id:String) {
        removePending(where:{$0.song.id==id})
        if let job=singingJob,job.scoreID==id {
            singingJob=nil
            job.cancel()
            history.set(job.commandID,"stopped")
        }
        if currentSong?.id==id {finishSong()}
        performances[id]=nil
        pianoScores[id]=nil
        renderedScores=renderedScores.filter{$0.value.id != id}
    }
    private func importScore(_ score:PetScore,id:String,digest:String)->PetJSON {
        func fail(_ code:String,_ reason:String)->PetJSON {
            let failure=PetCommand.Failure(id,code,reason)
            history.set(id,"failed",failure.json)
            return failure.response(controlState())
        }
        if let saved=renderedScores[digest],isAvailable(saved.id) {
            var info=saved.info
            info["cached"]=true
            info["available"]=true
            history.describe(id,info)
            history.set(id,"completed")
            return PetCommand.reply(id,phase:"accepted",state:controlState()).merging(info){old,_ in old}
        }
        if !score.pianoOnly && singingJob != nil {return fail("busy","已有乐谱正在合成，请稍后用新命令 ID 导入")}
        let preparing=singingJob.map { performances[$0.scoreID]==nil ? 1:0 } ?? 0
        guard performances.count+pianoScores.count+preparing<3 else{return fail("score_limit","最多保留三份临时乐谱，请先用 discard_score 清除旧谱")}
        let key="score-"+UUID().uuidString
        if score.pianoOnly {
            let song=score.song(key)
            let length=ScoreTimeline(song).end
            let info:PetJSON=["score_id":key,"notes":score.notes,"mode":"piano_only","engine":"grand",
                              "available":true,"total_ms":length*1000/ScoreTimeline.rate]
            pianoScores[key]=song
            renderedScores[digest]=(key,info)
            history.describe(id,info)
            history.set(id,"completed")
            return PetCommand.reply(id,phase:"completed",state:controlState()).merging(info){old,_ in old}
        }
        guard PetLocal.singingInstalled(speechVoice) else{return fail("voice_unavailable","所选实验性歌声未安装或未验证；请主动安装可选语音包，不会自动下载或替换音色")}
        guard PetLocal.portableGuideSupports(score.vocalPlan) else{return fail("experimental_score_unsupported","实验性歌声目前仅支持单声部0.5–120秒、最多256个唱字、MIDI48–79、每音至少70毫秒且不重叠；暂不支持叠唱。可选择纯钢琴。")}
        let job=SingingJob(key,id)
        let details:PetJSON=["score_id":key,"bars":score.bars,"notes":score.notes,"engine":PetLocal.experimentalSingingEngine,"guide_version":PetLocal.experimentalGuideVersion,"experimental":true,"voice":speechVoice,"mode":"piano_and_voice",
                             "prepared_frames":0,
                             "prepared_ms":0,"total_ms":(score.vocalPlan["end"] as? Int ?? 0)*1000/ScoreTimeline.rate]
        do {
            try job.start(score,progress:{ [weak self] track,n,ready in
                guard let self,self.singingJob?.scoreID==key else{return}
                var status=details
                status["prepared_ms"]=n*1000/ScoreTimeline.rate
                status["prepared_frames"]=n
                self.history.describe(id,status)
                if ready && n<track.stream.count {self.performances[key]=track}
            },telemetry:{ [weak self] event in
                guard let self,self.singingJob?.scoreID==key else{return}
                self.history.describe(id,event.historyDetails)
                self.publishStatus()
            }) { [weak self] output,reason,coverage in
                guard let self,self.singingJob?.scoreID==key else{return}
                self.singingJob=nil
                if let output {
                    self.performances[key]=output
                    if let coverage {
                        var status=details
                        status["prepared_ms"]=output.stream.count*1000/ScoreTimeline.rate
                        status["prepared_frames"]=output.stream.count
                        status["syllables"]=coverage.total
                        status["active_syllables"]=coverage.active
                        self.renderedScores[digest]=(key,status)
                        self.history.describe(id,status)
                    }
                    self.history.set(id,"completed")
                } else {
                    self.removePending(where:{$0.song.id==key})
                    self.performances[key]=nil
                    if self.performance?.song.id==key {self.finishSong("failed")}
                    let failure=PetCommand.Failure(id,reason,"Seed-VC 歌声预生成失败，请检查可选歌声包和本机算力。无自动旧声线回退。")
                    self.history.set(id,"failed",failure.json)
                }
            }
        } catch {return fail("voice_unavailable","需要本机 Seed-VC 可选歌声能力包")}
        singingJob=job
        history.describe(id,details)
        history.set(id,"in_progress")
        return PetCommand.reply(id,phase:"accepted",state:controlState()).merging(details){old,_ in old}
    }

    func publishStatus() {
        let job=singingJob
        let stamp=StatusStamp(mode:mode,preview:preview>0,playbackID:playbackID,
            progress:mode == .score ? max(0,previousSample)/(ScoreTimeline.rate/2):(speech?.elapsedMS ?? 0)/500,
            buffering:mode == .score && stage.status=="缓冲",
            playing:mode == .score && previousSample >= (solo?.motion.timeline.strikes.first?.contact ?? Int.max),
            chibi:stage.chibi,expression:stage.expression,keys:stage.keysOn,voice:stage.voiceOn,visible:panel.isVisible,
            speechID:speech?.id,speaking:speech?.speaking ?? false,api:localAPI.running,
            style:character.style,
            revision:history.revision,preparing:job?.commandID,
            prepared:job.flatMap{history[$0.commandID]?.details["prepared_ms"] as? Int}.map{$0/500} ?? 0,
            generationSeq:job.flatMap{history[$0.commandID]?.details["generation_seq"] as? Int} ?? 0,
            available:job.map{isAvailable($0.scoreID)} ?? false)
        guard stamp != lastStamp else{return}
        lastStamp=stamp
        statusToken=UUID().uuidString
        guard controlListener != nil, !signalScheduled else{return}
        signalScheduled=true
        DispatchQueue.main.async { [weak self] in
            self?.signalScheduled=false
            self?.controlListener?.signalChange()
        }
    }
    func controlState()->PetJSON {
        if applyingControl {publishStatus()}
        let frame=mode == .score ? max(0,piano?.scoreFrame ?? previousSample):0
        let activity:String, playback:String
        switch mode {
        case .ready:activity="idle";playback=preview>0 ? "preview":"idle"
        case .soloReady:activity="solo";playback="ready"
        case .opening:activity="follow";playback="connecting"
        case .live:activity="follow";playback="listening"
        case .demo:activity="demo";playback="demo"
        case .failed:activity="idle";playback="failed"
        case .score:
            activity="solo"
            playback=frame >= (solo?.motion.timeline.strikes.first?.contact ?? Int.max) ? "playing":"preparing"
        }
        var result:PetJSON=[
            "mode":activity,"playback":playback,
            "local_api":localAPI.running,"speech_voice":PetSpeech.installed(speechVoice) ? speechVoice:"unavailable",
            "speech_available":PetSpeech.installed(speechVoice),"humming_available":PetLocal.hummingInstalled(speechVoice),"singing_available":PetLocal.singingInstalled(speechVoice),"singing_experimental":PetLocal.singingInstalled(speechVoice),
            "singing_status":PetLocal.singingInstalled(speechVoice) ? "experimental_short_score":"not_installed_or_not_verified",
            "singing_limits":["experimental":true,"max_seconds":120,"max_syllables":256,"midi_min":48,"midi_max":79,"min_note_ms":70,"counter":false] as PetJSON,
            "app_version":appVersion,"score_versions":[1,2,3],"performance_modes":PetCommand.performanceModes,
            "saved_score_count":savedScores.entries.count,"random_show":showMode as Any? ?? NSNull(),"saved_preparing":savedWaiting?.library as Any? ?? NSNull(),"status_token":statusToken,"queue":pending.map(\.json),"queue_limit":PetCommand.queueLimit,
            "last_playback":lastPlayback as Any? ?? NSNull(),
            "last_change":history.lastChange as Any? ?? NSNull(),
            "current_song":currentSong?.id as Any? ?? NSNull(),
            "playback_id":playbackID as Any? ?? NSNull(),
            "elapsed_ms":frame*1000/ScoreTimeline.rate,
            "duration_ms":(solo?.motion.timeline.end ?? 0)*1000/ScoreTimeline.rate,
            "active_keys":mode == .score ? stage.scoreKeys.sorted():[],
            "output_active":mode == .score && (piano?.peak ?? 0)>0.0001,
            "skin":stage.chibi ? "chibi":"anime","expression":stage.expression,
            "piano_enabled":stage.keysOn,"humming_enabled":stage.voiceOn,
            "visible":dock.logicallyVisible,"desktop_life":dock.lifeState,"desktop_life_reason":dock.blockedReason
        ]
        let touch = character.touch
        result["piano_character"] = [
            "style": character.style.rawValue, "title": character.style.title,
            "enabled": touch.enabled, "heartbeat_bpm": Int(touch.heartBPM.rounded()),
            "breaths_per_minute": Int(touch.breathsPerMinute.rounded()),
            "cpu_linked": character.cpuLinked, "memory_linked": character.memoryLinked
        ] as PetJSON
        if let speech {
            result["mode"]="speech"
            result["playback"]=speech.speaking ? "speaking":"synthesizing"
            result["output_active"]=speech.mouth>0.01
            result["elapsed_ms"]=speech.elapsedMS
            result["duration_ms"]=speech.durationMS
            result["speech"]=["command_id":speech.id,"voice":speech.voice,"mouth_open":speech.mouth,
                "engine":"fishy-vits-v2","voice_active":speech.mouth>0.01] as PetJSON
        }
        if let job=singingJob,let info=history[job.commandID]?.details {
            var preparation:PetJSON=["command_id":job.commandID,"available":isAvailable(job.scoreID),
                "prepared_ms":info["prepared_ms"] as? Int ?? 0,"total_ms":info["total_ms"] as? Int ?? 0,
                "elapsed_ms":savedWaiting.map{Int(max(0,ProcessInfo.processInfo.systemUptime-$0.started)*1000)} ?? (info["generation_elapsed_ms"] as? Int ?? 0)]
            for field in ["generation_phase","guide_ms","converted_ms","generation_block","generation_blocks",
                          "generation_feature","generation_feature_index","generation_feature_count",
                          "conversion_eta_ms","rtf_upper"] {
                if let value=info[field] {preparation[field]=value}
            }
            result["preparing_score"]=preparation
        }
        if let song=currentSong, temporaryPiano(song.id) {
            advanceScore(frame)
            result["active_keys"]=stage.scoreKeys.sorted()
            let levels=piano?.scoreLevels ?? (piano:Float(0),voice:Float(0))
            result["performance"]=[
                "score_id":song.id,"mode":"piano_only","engine":"grand",
                "piano_active":levels.piano>0.0001,"voice_active":levels.voice>0.0001,
                "mouth_open":stage.scoreMouth ?? 0,"sample_rate":ScoreTimeline.rate,"frame":frame,
                "left_pressed":stage.leftPresses.count,"right_pressed":stage.rightPresses.count,
                "pressed_fingers":stage.rightPresses.count+stage.leftPresses.count
            ] as PetJSON
        } else if let performance {
            advanceScore(frame)
            result["active_keys"]=stage.scoreKeys.sorted()
            let levels=piano?.scoreLevels ?? (piano:Float(0),voice:Float(0))
            let ready=performance.stream.available
            result["performance"]=[
                "score_id":performance.song.id,"mode":"piano_and_voice",
                "engine":PetLocal.experimentalSingingEngine,"guide_version":PetLocal.experimentalGuideVersion,"experimental":true,"voice":speechVoice,"prepared_frames":ready,
                "buffering":ready<performance.stream.count && frame>=ready,
                "prepared_ms":ready*1000/ScoreTimeline.rate,
                "piano_active":levels.piano>0.0001,"voice_active":levels.voice>0.0001,
                "mouth_open":stage.scoreMouth ?? 0,
                "syllable_index":performance.index(at:frame) as Any? ?? NSNull(),
                "sample_rate":ScoreTimeline.rate,"frame":frame,
                "pressed_fingers":stage.rightPresses.count+stage.leftPresses.count
            ] as PetJSON
        }
        return result
    }

    func apply(_ request:PetCommand)->PetJSON {
        precondition(Thread.isMainThread)
        let id=request.id
        func failure(_ code:String,_ message:String)->PetJSON {
            PetCommand.Failure(id,code,message).response(controlState())
        }
        if request.deadline<=PetCommand.nowMS {return failure("timeout","命令已过期")}
        if request.readOnly {
            var reply=PetCommand.reply(id,phase:"completed",state:controlState())
            if request.name=="wait_for_status" {
                reply["changed"]=request.value != statusToken
            } else if request.name=="list_saved_scores" {
                reply["scores"]=savedScores.listed.map(\.info)
            } else if request.name=="list_songs" {
                reply["songs"]=library.map {song -> PetJSON in
                    ["id":song.id,"title":song.title,"composer":song.composer,
                     "duration_ms":Int((song.duration*1000).rounded()),"excerpt":song.excerpt]
                }
            } else if !request.value.isEmpty {
                guard let entry=history[request.value] else{return failure("not_found","没有这条近期写操作记录")}
                var operation=entry.operation
                if let key=operation["score_id"] as? String {operation["available"]=isAvailable(key)}
                reply["operation"]=operation
            }
            return reply
        }
        if let known=history[id] {
            guard known.name==request.name && known.value==request.value && known.performanceMode==request.performanceMode
                    && known.expectedPlaybackID==request.expectedPlaybackID else{
                return failure("command_conflict","该命令 ID 已用于另一项操作")
            }
            var replay=PetCommand.reply(id,phase:known.phase,state:controlState(),error:known.error)
            replay.merge(known.details){current,_ in current}
            if let key=known.details["score_id"] as? String {replay["available"]=isAvailable(key)}
            replay["replayed"]=true
            return replay
        }
        guard !applyingControl else{return failure("busy","正在应用另一条命令")}
        applyingControl=true
        defer {applyingControl=false}
        history.start(request)
        func finish(_ phase:String="completed",_ error:PetJSON?=nil)->PetJSON {
            history.set(id,phase,error)
            return PetCommand.reply(id,phase:phase,state:controlState(),error:error)
        }
        func reject(_ code:String,_ message:String)->PetJSON {
            finish("failed",PetCommand.Failure(id,code,message).json)
        }
        if let expected=request.expectedPlaybackID,expected != (playbackID ?? "") {
            return reject("playback_changed","当前播放已变化，请重新查看状态")
        }
        func play(_ song:ScoreSong,_ duet:Performance?=nil)->PetJSON {
            if request.enqueue {
                guard pending.count<PetCommand.queueLimit else{return reject("queue_full","最多可排 16 首待播曲目")}
                if speech != nil {return reject("busy","正在说话，请等说完或先停止说话")}
                if mode == .demo || preview>0 || touching {
                    return reject("busy","正在试听、演示或手动弹琴，请稍后再排队")
                }
                let entry=PendingPlayback(id:id,song:song,duet:duet,performanceMode:request.performanceMode)
                history.describe(id,["queue_id":id])
                if mode == .score {
                    pending.append(entry)
                    return finish("queued").merging(["queue_id":id]){a,_ in a}
                }
            }
            startSong(song,requestID:id,duet:duet)
            guard mode == .score,playbackID==id else{return reject("piano_unavailable","演奏未能开始")}
            var ack=finish("accepted")
            if request.enqueue {ack["queue_id"]=id}
            return ack
        }
        switch request.name {
        case "speak_text":
            guard speech==nil,mode != .score,mode != .demo,mode != .opening,preview==0,!touching,desk?.listening != true else{
                return reject("busy","当前正在演奏、收音或说话，请稍后再试")
            }
            guard PetSpeech.installed(speechVoice),let text=request.arguments["text"] as? String else {
                return reject("voice_unavailable","当前版本缺少所选的本机 Fishy 音色")
            }
            let previous=mode
            cancel()
            resumeSpeech=previous
            desk?.silenceWake()
            let job=PetSpeech(id,speechVoice)
            speech=job
            stage.status="说话";stage.detail="准备中"
            history.describe(id,["voice":speechVoice,"engine":"fishy-vits-v2"])
            do {
                try job.start(text,playing:{ [weak self] in
                    guard let self,self.speech?.id==id else{return}
                    self.stage.detail=self.speechVoice=="yuyujiang" ? "鱼鱼酱":"鱼鱼姐"
                    self.history.set(id,"in_progress")
                },finished:{ [weak self] success in
                    guard let self,self.speech?.id==id else{return}
                    self.endSpeech(success ? "completed":"failed")
                })
            } catch {
                endSpeech("failed")
                return reject("speech_failed","无法启动本机 Fishy 语音引擎")
            }
            return finish("accepted")
        case "stop_speaking":endSpeech("stopped")
        case "set_speech_voice":
            guard speech==nil else{return reject("busy","请先停止说话")}
            guard PetSpeech.installed(request.value) else{return reject("voice_unavailable","所选的本机音色不可用")}
            if speechVoice != request.value {
                cancel();if let job=singingJob {discardPerformance(job.scoreID)}
                for key in Array(performances.keys) {discardPerformance(key)}
                SingingJob.shutdown();defaults.set(request.value,forKey:"fishyVoice")
                stage.voiceOn=stage.voiceOn && PetLocal.hummingInstalled(request.value)
                piano?.stop();piano=nil;configureSound()
            }
        case "start_random_show":
            cancel();showMode=request.value;stage.status="随机演出";return finish()
        case "play_saved_score":
            guard let entry=savedScores.entries[request.value] else{return reject("unknown_score","收藏谱不存在")}
            if let waiting=savedWaiting,waiting.library==entry.id,waiting.voice==speechVoice {
                // Re-clicking the same song and voice observes the existing generation.
                let detail:PetJSON=["reused_preparation":true,"prepare_command_id":waiting.prepare,"original_request_id":waiting.request]
                history.describe(id,detail)
                caption.show("正在准备这首歌，不用重复点击哦。",seconds:4)
                if canDraw {redraw(clock)}
                return finish("completed").merging(detail){current,_ in current}
            }
            cancel()
            guard prepareSaved(entry,requestID:id) else{return reject("prepare_failed","收藏谱准备失败")}
            return finish("accepted")
        case "delete_saved_score":
            do {try savedScores.delete(request.value)} catch {return reject("delete_failed","未能删除指定收藏谱")}
        case "enqueue_piano":
            guard let score=request.score,score.pianoOnly,let raw=request.arguments["score"] as? PetJSON else{return reject("invalid_score","请提供 v3 双手钢琴谱")}
            do {let entry=try savedScores.save(raw);history.describe(id,["library_id":entry.id])} catch {return reject("save_failed","未能保存私有乐谱")}
            return play(score.song("once-"+UUID().uuidString))
        case "import_score":
            guard let score=request.score,let raw=request.arguments["score"] as? PetJSON else{return reject("invalid_score","缺少有效的乐谱")}
            do {
                let entry=try savedScores.save(raw)
                history.describe(id,["library_id":entry.id])
                var reply=importScore(score,id:id,digest:request.value)
                reply["library_id"]=entry.id
                return reply
            } catch {return reject("save_failed","未能保存私有乐谱")}
        case "play_performance","enqueue_performance":
            if let song=pianoScores[request.value] {
                guard request.performanceMode=="piano_only" else{return reject("mode_mismatch","双手钢琴谱请用 piano_only")}
                return play(song)
            } else if let duet=performances[request.value] {
                guard request.performanceMode=="piano_and_voice" else{return reject("mode_mismatch","带词谱请用 piano_and_voice")}
                return play(duet.song,duet)
            } else if singingJob?.scoreID==request.value {
                return reject("score_not_ready","正在准备首句，请等 available 为真后用新命令 ID 弹唱")
            } else {return reject("unknown_score","未找到临时乐谱，请先导入")}
        case "discard_score":
            guard singingJob?.scoreID==request.value || isAvailable(request.value) else{
                return reject("unknown_score","临时乐谱已不存在")
            }
            discardPerformance(request.value)
        case "play_song","enqueue_song":
            guard let song=library.first(where:{$0.id==request.value}) else{
                return reject("unknown_song","曲目不存在，请通过 list_songs 选择 song_id。")
            }
            return play(song)
        case "remove_queued":
            guard pending.contains(where:{$0.id==request.value}) else{return reject("not_queued","没有这项待播曲目")}
            removePending(where:{$0.id==request.value})
        case "clear_queue":
            removePending()
        case "skip_playback":
            if savedWaiting != nil {cancelSavedWait();return finish()}
            guard mode == .score else{return reject("not_playing","当前没有正在演奏的曲目")}
            finishSong("skipped")
        case "stop_playback":
            stopShow();cancelSavedWait()
            removePending()
            if mode == .score {finishSong()}
            else if mode == .demo || preview>0 {
                if shouldResume {begin()} else {cancel()}
            }
        case "set_mode":
            switch request.value {
            case "idle":cancel()
            case "solo":
                if mode != .score {cancel();mode = .soloReady;stage.status="待奏";stage.detail="选择曲目"}
            case "follow":
                if mode == .opening {return reject("busy","正在连接系统音频")}
                if mode != .live {begin(requestID:id);return finish("accepted")}
            default:return reject("invalid_arguments","未知模式")
            }
        case "set_skin":
            if stage.chibi != (request.value=="chibi") {changeSkin()}
        case "set_expression":stage.expression=request.value
        case "set_piano_enabled","set_humming_enabled":
            let keys=request.name=="set_piano_enabled"
            if (keys ? stage.keysOn:stage.voiceOn) != request.enabled {switchSound(keys:keys)}
            if (keys ? stage.keysOn:stage.voiceOn) != request.enabled {
                return reject("audio_unavailable","无法应用声音开关")
            }
        default:return reject("unknown_tool","未知命令")
        }
        view.needsDisplay=true
        return finish()
    }
}

@main
private enum Run {
    static let delegate=WhaleApp()
    static func main(){
        let app=NSApplication.shared
        guard SinglePet.claim() else {
            DistributedNotificationCenter.default().postNotificationName(SinglePet.reveal,object:nil,userInfo:nil,deliverImmediately:true)
            return
        }
        app.delegate=delegate
        app.run()
    }
}
