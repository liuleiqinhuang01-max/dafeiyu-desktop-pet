// Appended to App.swift by test-interaction.sh. No audio tap, samples or sound output.
private final class SystemAudio {
    var active=false, starts=0
    func stop() { active=false }
    func start(handler:@escaping ([Float],Double)->Void) throws {
        precondition(!active)
        starts+=1
        active=true
    }
}

private final class PianoMonitor {
    let title="silent"
    var scoreFrame:Int?
    var touch = PianoTouch()
    func setTouch(_ value: PianoTouch) { touch = value }
    var running=true
    var peak:Double { 0 }
    init(preferInstalled:Bool){}
    func prepare() throws { running=true }
    var scoreLevels:(piano:Float,voice:Float) { (0,0) }
    func startScore(_ song:ScoreTimeline,vocal:[Float]=[],stream:VocalStream?=nil)->Bool { scoreFrame=0; return running }
    func stopScore() { scoreFrame=nil }
    func stop() { running=false }
    func update(_ midi:Int?){}
    func follow(_ note:Int?,keys:Bool,vowel:Int?,level:Double,velocity:Int){}
}

@main private enum InteractionTest {
    static let domain="local.tide.interaction.test."+UUID().uuidString
    static let preferences=UserDefaults(suiteName:domain)!
    static func main() {
        defer {preferences.removePersistentDomain(forName:domain)}
        _=NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let app=WhaleApp()
        app.exerciseSessions()
        app.exerciseControls()
        app.applicationWillTerminate(Notification(name:NSApplication.willTerminateNotification))
    }
}

extension WhaleApp {
    fileprivate func exerciseSessions() {
        panel=NSPanel(contentRect:CGRect(x:0,y:0,width:310,height:232.5),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.contentView=view
        view.app=self
        guard let display=PetScreen.desktop().first else{fatalError("AppKit interaction check requires a logged-in Mac display")}
        dock=WindowDock(panel,prefs:defaults,width:widths[scaleIndex],reduceMotion:{true})
        precondition(defaults===InteractionTest.preferences)
        let songs=ScoreLibrary.load(URL(fileURLWithPath:"Assets/Scores"))
        precondition(songs.map(\.id)==ScoreLibrary.ids)
        library=songs
        func waitUntilLive(_ expected:Int) {
            io.sync {}
            let end=Date().addingTimeInterval(2)
            while mode == .opening && Date()<end {RunLoop.main.run(until:Date().addingTimeInterval(0.01))}
            precondition(mode == .live && stage.listening && !stage.busy && currentSong == nil)
            precondition(io.sync {grab.active && grab.starts==expected})
        }
        func verifySong(_ index:Int) {
            precondition(mode == .score && !stage.listening && stage.keysOn && currentSong?.id==songs[index].id)
            precondition(io.sync {!grab.active})
        }
        stage.keysOn=false
        stage.voiceOn=true
        startSong(songs[0])
        verifySong(0)
        func menuSelection(_ title:String,_ tag:Int) {
            refreshMenu()
            guard let submenu=menu.item(withTitle:"外观与位置")?.submenu?.item(withTitle:title)?.submenu,
                  let item=submenu.item(withTag:tag) else{fatalError("missing menu item")}
            act(item)
        }
        let originalSession=serial
        let playingID = playbackID
        for next in [PianoCharacter.Style.gentle, .bold, .written, .lively] {
            refreshMenu()
            let name = "演奏性格 · " + character.style.title
            guard let item = menu.item(withTitle:"演奏设置")?.submenu?.item(withTitle: name)?.submenu?.items.first(where: {
                $0.representedObject as? String == next.rawValue
            }) else { fatalError("missing character choice") }
            act(item)
            precondition(defaults.string(forKey: PianoCharacter.settingsKey) == next.rawValue)
            let state = controlState()["piano_character"] as! PetJSON
            precondition(state["style"] as? String == next.rawValue)
            precondition(piano?.touch.enabled == (next != .written))
            precondition((stage.breathing != nil) == (next != .written))
            precondition(playbackID == playingID && serial == originalSession && piano?.scoreFrame == 0)
        }
        print("PASS style menu, off switch, saved choice and live changes without a new ticket")
        let bounds=display.visible
        let center=CGPoint(x:panel.frame.midX,y:panel.frame.midY)
        let mouse=CGPoint(x:bounds.minX+panel.frame.width/2+18,y:bounds.midY)
        dock.down(at:center)
        dock.move(to:mouse)
        precondition(panel.frame.minX==bounds.minX+18)
        dock.up(at:mouse)
        precondition(dock.position?.side == .left)
        let attached=panel.frame
        changeSkin()
        precondition(stage.chibi && panel.frame==attached)
        menuSelection("桌宠大小",20)
        precondition(panel.frame.width==310 && panel.frame.minX==bounds.minX+8)
        menuSelection("边缘吸附",46)
        precondition(panel.frame.minX==bounds.minX+12)
        menuSelection("边缘吸附",41)
        precondition(dock.options.distance==12)
        menuSelection("边缘吸附",40)
        precondition(!dock.options.enabled && dock.position?.side==nil)
        verifySong(0)
        precondition(serial==originalSession)
        print("PASS solo survives drag, snap, skin, size, inset, distance and disabling via application menus")
        toggle()
        precondition(mode == .ready && !stage.keysOn && piano?.scoreFrame==nil)
        precondition(io.sync {!grab.active && grab.starts==0})
        print("PASS idle → solo → user stop → idle, keys restored")
        begin()
        waitUntilLive(1)
        startSong(songs[0])
        verifySong(0)
        piano?.scoreFrame=44100
        presentScore()
        startSong(songs[1])
        verifySong(1)
        toggle()
        waitUntilLive(2)
        precondition(!stage.keysOn && piano?.scoreFrame==nil && stage.scorePose==nil)
        print("PASS follow → solo → song change → stop → follow, no second input")
        startSong(songs[0])
        verifySong(0)
        piano?.scoreFrame=solo!.motion.timeline.end
        tickScore(clock)
        waitUntilLive(3)
        print("PASS natural completion → follow")
        cancel()
        begin()
        startSong(songs[0])
        verifySong(0)
        RunLoop.main.run(until:Date().addingTimeInterval(0.02))
        verifySong(0)
        finishSong()
        waitUntilLive(5)
        print("PASS late input callback ignored during solo, previous intent restored")
        cancel()
        io.sync {}
        precondition(!grab.active)
        // Real production session entry points with a silent test monitor:
        // no displayed second desk pet, no playback, no user scores.
        let transfer=ScoreSong(id:"contact-transfer",title:"Contact transfer",composer:"",source:"",edition:"",excerpt:true,
            notes:[ScoreNote(time:0,duration:1.5,pitch:60,velocity:65,hand:"right"),
                   ScoreNote(time:0.8,duration:0.2,pitch:77,velocity:65,hand:"right")])
        let following=ScoreSong(id:"contact-following",title:"Contact following",composer:"",source:"",edition:"",excerpt:true,
            notes:[ScoreNote(time:0,duration:0.3,pitch:55,velocity:65,hand:"left")])
        startSong(transfer)
        let track=solo!.motion.right
        piano?.scoreFrame=track[0].contact;presentScore()
        precondition(stage.scoreKeys==[60] && controlState()["active_keys"] as? [Int]==[60])
        let approach=(track[1].begin+track[1].contact)/2
        piano?.scoreFrame=approach;presentScore()
        precondition(stage.scoreKeys.isEmpty && stage.soundingScoreKeys==[60])
        precondition((controlState()["active_keys"] as? [Int])?.isEmpty==true)
        piano?.scoreFrame=track[1].contact;presentScore()
        precondition(stage.scoreKeys==[77] && stage.soundingScoreKeys==[60,77])
        startSong(following)
        precondition(stage.scoreKeys.isEmpty && stage.soundingScoreKeys.isEmpty)
        piano?.scoreFrame=ScoreTimeline.countIn;presentScore()
        precondition(stage.scoreKeys==[55])
        finishSong()
        precondition(mode == .ready && stage.scoreKeys.isEmpty && stage.soundingScoreKeys.isEmpty)
        // Continuous random-show skip and completion reuse the same production
        // cancellation/start boundaries; use only these two original fixtures.
        library=[transfer,following];showMode="piano"
        precondition(tickSavedOrShow() && mode == .score && stage.scoreKeys.isEmpty)
        let firstID=currentSong!.id
        piano?.scoreFrame=ScoreTimeline.countIn;presentScore()
        precondition(!stage.scoreKeys.isEmpty)
        finishSong("skipped")
        precondition(stage.scoreKeys.isEmpty && stage.soundingScoreKeys.isEmpty)
        precondition(tickSavedOrShow() && mode == .score && currentSong!.id != firstID && stage.scoreKeys.isEmpty)
        piano?.scoreFrame=ScoreTimeline.countIn;presentScore()
        precondition(!stage.scoreKeys.isEmpty)
        piano?.scoreFrame=solo!.motion.timeline.end;tickScore(clock)
        precondition(stage.scoreKeys.isEmpty && stage.soundingScoreKeys.isEmpty)
        cancel();library=songs
        print("PASS production score draw, rapid switch, stop and random show have no ghost lights")
        let stationary=panel.frame
        func event(_ type:NSEvent.EventType, _ key:Int?)->NSEvent {
            let coord=key.map { Keys.target($0) } ?? CGPoint(x:0,y:195)
            let local=CGPoint(x:(coord.x+360)*view.ratio,y:coord.y*view.ratio)
            let p=view.convert(local,to:nil)
            return NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],timestamp:clock,
                                      windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        }
        view.mouseDown(with:event(.leftMouseDown,60))
        precondition(touching && !dock.dragging && stage.note==60)
        view.mouseDragged(with:event(.leftMouseDragged,62))
        precondition(touching && !dock.dragging && stage.note==62)
        view.mouseUp(with:event(.leftMouseUp,62))
        precondition(!touching && panel.frame==stationary)
        view.mouseDown(with:event(.leftMouseDown,nil))
        precondition(dock.dragging && !touching)
        view.mouseUp(with:event(.leftMouseUp,nil))
        precondition(!dock.dragging && !touching)
        print("PASS PetView key glissando, release and character drag are independent")
        refreshMenu()
        let choices=menu.items.first{$0.title=="点歌与演出"}!.submenu!.items.first{$0.title.hasPrefix("内置曲库")}!.submenu!
        let items=choices.items.flatMap { item in item.submenu?.items ?? [item] }.filter{$0.tag==100}
        precondition(items.count==songs.count && menu.item(withTag:233)==nil)
        for (index,item) in items.enumerated() {
            precondition(item.title==songs[index].menuTitle && item.target===self)
            act(item)
            verifySong(index)
        }
        let bad=NSMenuItem()
        bad.tag=100;bad.representedObject="unknown"
        act(bad)
        verifySong(songs.count-1)
        refreshMenu()
        let stop=menu.item(withTag:233)!
        precondition(stop.isEnabled)
        act(stop)
        precondition(mode == .ready && currentSong==nil)
        print("PASS \(items.count) menu entries, sections, last song, invalid ID ignored, stop restored idle")
    }
}
