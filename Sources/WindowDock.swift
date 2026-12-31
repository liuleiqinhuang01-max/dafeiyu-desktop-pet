import AppKit
import QuartzCore

extension PetScreen {
    static func desktop()->[PetScreen] {
        NSScreen.screens.compactMap { screen in
            guard let number=screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else{return nil}
            let id: String
            if let uuid=CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() {
                id=CFUUIDCreateString(nil,uuid) as String
            } else { id="display-\(number)" }
            let f=screen.frame, safe=screen.safeAreaInsets
            // visibleFrame may already exclude both the menu bar and the notch.
            let usable=CGRect(x:f.minX+safe.left,y:f.minY+safe.bottom,
                              width:f.width-safe.left-safe.right,height:f.height-safe.top-safe.bottom)
            return PetScreen(id:id,frame:f,visible:screen.visibleFrame.intersection(usable),scale:screen.backingScaleFactor)
        }
    }
}

/// Draw the existing transparent portrait inside its own clipping container.
private final class LifeSpriteButton:NSButton {
    var sprite:NSImage?
    var walk:QWalkRig.Pose? {didSet{needsDisplay=true}}
    var pose:DesktopSpace.PeekPose? {didSet{ needsDisplay=true }}
    override var isFlipped:Bool {false}
    override func draw(_ dirtyRect:NSRect) {
        if let walk,let ctx=NSGraphicsContext.current?.cgContext {
            ctx.clear(bounds);QWalkRig.draw(in:ctx,bounds:bounds,pose:walk);return
        }
        guard let pose,let sprite,let ctx=NSGraphicsContext.current?.cgContext else{super.draw(dirtyRect);return}
        ctx.saveGState();ctx.clear(bounds);ctx.clip(to:bounds)
        ctx.translateBy(x:bounds.midX+pose.offset.x,y:bounds.midY+pose.offset.y)
        ctx.rotate(by:pose.lean)
        let side=min(bounds.width,bounds.height)*0.93
        let rect=CGRect(x:-side/2,y:-side/2,width:side,height:side)
        sprite.draw(in:rect,from:.zero,operation:.sourceOver,fraction:1)
        ctx.restoreGState()
    }
}

/// Main-thread window placement. No dependency on the playback or drawing timers.
final class WindowDock: NSObject {
    private struct Drag {
        let start:CGPoint
        let frame:CGRect
        let interrupted:Bool
        var side:DockSide?
        var lastPoint:CGPoint
        var moved=false
    }
    private let panel:NSPanel
    private let prefs:UserDefaults
    private let desktop:()->[PetScreen]
    private let reduceMotion:()->Bool
    private var screens=[PetScreen]()
    private var width:CGFloat
    private var drag:Drag?
    private var movement:Timer?
    private var watcher:Timer?
    private var observer:NSObjectProtocol?
    private var lifeTimer:Timer?
    private var idleCheck:(()->Bool)?
    private var occupied:(()->[CGRect]?)?
    private var tab:NSPanel?
    private(set) var tucked=false
    private var previewing=false
    private var hiddenExplicitly=false
    private var lastPointer=CGPoint.zero
    private var lastInteraction=Double(0)
    private var lastRoam=Double(0)
    private var roaming=false
    private var menuDepth=0
    private var tuckRequested=false
    private var nextPeek=Double.infinity
    private var autoLookUntil=Double(0)
    private var autoGoal:DesktopSpace.IdleRoute?
    private var autoSegment=0
    private var automaticLife=true
    private var routeCheckAt=Double(0)
    private let routeQueue=DispatchQueue(label:"local.tide.desktop-life.route",qos:.utility)
    private var routeEpoch=UUID()
    private var peekFrame:CGRect?
    private var tabButton:LifeSpriteButton?
    private var peekAnimation:Timer?
    private var peekBegan=Double(0)
    private var retreatAt:Double?
    private var peekSide:DockSide = .right
    private var skin:()->Bool={false}
    var idleWindowFrame:CGRect? {tab?.isVisible == true ? tab?.frame:nil}
    var idlePlannedRoute:DesktopSpace.IdleRoute? {autoGoal}
    var idleWalkPose:QWalkRig.Pose? {tabButton?.walk}
    var idleRouteSegment:Int {autoSegment}
    var idleSpritePose:DesktopSpace.PeekPose? {tabButton?.pose}
    // Owned-view bitmap for deterministic visual regression; never captures
    // the WindowServer, neighbouring applications or the user screen.
    func idleSpritePixels()->(UInt64,Int)? {
        guard let button=tabButton,button.pose != nil else{return nil}
        let w=Int(button.bounds.width),h=Int(button.bounds.height)
        guard w>0,h>0,let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:h,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:w*4,bitsPerPixel:32),
            let context=NSGraphicsContext(bitmapImageRep:rep),let bytes=rep.bitmapData else{return nil}
        NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=context
        button.draw(button.bounds)
        NSGraphicsContext.restoreGraphicsState()
        var hash:UInt64=1469598103934665603,visible=0
        for i in 0..<(w*h*4){hash=(hash ^ UInt64(bytes[i])) &* 1099511628211;if i%4==3 && bytes[i]>8 {visible+=1}}
        return (hash,visible)
    }
    private var peekManual=false
    private(set) var blockedReason="starting"
    var lifeState:String {
        if hiddenExplicitly {return "hidden"}
        if roaming {return "walking"}
        if peekOnly {return "peeking"}
        if previewing {return "preview"}
        if tucked {return "tucked"}
        return position?.side == nil ? "free":"attached"
    }
    var lifeSummary:String {
        "位置：\(lifeState) · \(blockedReason) · 窗口几何\(occupied?() == nil ? "不可用":"可用")"
    }
    private func edge(_ saved:PetPosition,_ screen:PetScreen)->DockSide {
        let anchor=screen.restore(saved,width:width,options:options)
        return saved.side ?? DockSide.allCases.min{$0.distance(anchor,in:screen.visible)<$1.distance(anchor,in:screen.visible)} ?? .right
    }
    private func bodyImage()->NSImage? {
        let name=skin() ? "Chibi":"Whale"
        let url=Bundle.main.url(forResource:name,withExtension:"png") ?? URL(fileURLWithPath:"Assets/"+name+".png")
        return NSImage(contentsOf:url)
    }
    private func headImage()->NSImage? {
        guard let image=bodyImage() else{return nil}
        let size=image.size
        guard size.width>0,size.height>0 else{return nil}
        let crop=CGRect(x:size.width*0.28,y:size.height*0.53,width:size.width*0.44,height:size.height*0.46)
        return NSImage(size:NSSize(width:90,height:90),flipped:false){rect in
            image.draw(in:rect,from:crop,operation:.sourceOver,fraction:1)
            return true
        }
    }

    private var autoHome:PetPosition?
    private(set) var peekOnly=false
    private var walkBegan=Double(0)
    private var direction=CGFloat(0)
    var walkingPose:(lean:CGFloat,bob:CGFloat)? {
        guard roaming,autoHome != nil else{return nil}
        return (direction*0.025,abs(sin((CACurrentMediaTime()-walkBegan)*11))*3)
    }
    var autonomous:Bool {peekOnly || autoHome != nil}

    var lifeEnabled:Bool {prefs.object(forKey:"dock.life") as? Bool ?? true}
    var logicallyVisible:Bool {panel.isVisible || tab?.isVisible == true}
    var hasRecallTab:Bool {tab?.isVisible == true}

    private(set) var options:DockOptions
    private(set) var position:PetPosition?
    var dragging:Bool {drag != nil}
    var animating:Bool {movement != nil}

    init(_ panel:NSPanel, prefs:UserDefaults, width:CGFloat,
         desktop:@escaping ()->[PetScreen]=PetScreen.desktop,
         reduceMotion:@escaping ()->Bool={NSWorkspace.shared.accessibilityDisplayShouldReduceMotion}) {
        self.panel=panel;self.prefs=prefs;self.width=width
        self.desktop=desktop;self.reduceMotion=reduceMotion
        options=DockOptions(prefs)
        position=PetPosition.load(prefs)
        super.init()
        restore()
        observer=NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,
                                                       object:nil,queue:.main) { [weak self] _ in self?.refresh() }
        // Dock auto-hide and switching Spaces can change the usable area without changing resolution.
        let timer=Timer(timeInterval:1.0,repeats:true) { [weak self] _ in
            guard let self else{return}
            self.refresh()
            // A display disconnect or Space switch may swallow the mouse-up.
            if let state=self.drag, NSEvent.pressedMouseButtons & 1 == 0 {
                self.up(at:state.lastPoint)
            }
        }
        timer.tolerance=0.2
        RunLoop.main.add(timer,forMode:.common)
        watcher=timer
    }
    deinit {
        lifeTimer?.invalidate()
        peekAnimation?.invalidate()
        tab?.orderOut(nil)
        watcher?.invalidate()
        movement?.invalidate()
        if let observer {NotificationCenter.default.removeObserver(observer)}
    }

    func refresh() {
        let next=desktop()
        guard !next.isEmpty else{return}
        if drag != nil, next.contains(where:{$0.id==position?.display}) {return}
        if next != screens || position==nil {
            if autonomous {cancelAuto()}
            let wasTucked=tucked
            restore(on:next)
            if wasTucked {tucked=false;tuck()}
        }
    }

    private func restore(on available:[PetScreen]?=nil, home:Bool=false) {
        let next=available ?? desktop()
        guard let primary=next.first else{return}
        screens=next
        drag=nil
        if home {
            let frame=primary.home(width)
            place(primary.position(frame,side:nil),on:primary)
        } else if var saved=position {
            let screen=next.first{$0.id==saved.display} ?? primary
            saved.display=screen.id
            if !options.enabled {saved.side=nil}
            place(saved,on:screen)
        } else if let legacy=prefs.string(forKey:"origin") {
            let origin=NSPointFromString(legacy)
            let frame=CGRect(origin:origin,size:primary.size(for:width))
            if origin.x.isFinite, origin.y.isFinite, let screen=PetScreen.choose(next,rect:frame),
               screen.frame.intersects(frame) {
                place(screen.position(screen.constrain(frame,width:width),side:nil),on:screen)
            } else {place(primary.position(primary.home(width),side:nil),on:primary)}
        } else {place(primary.position(primary.home(width),side:nil),on:primary)}
    }
    func reset() {reveal();restore(home:true)}
    func resize(_ width:CGFloat) {let wasTucked=tucked;reveal();self.width=width;restore();if wasTucked {tuck()}}

    func configure(_ next:DockOptions) {
        if options==next {return}
        let unpin=options.enabled && !next.enabled
        if tucked {reveal()}
        options=next
        next.save(prefs)
        if unpin,let screen=screens.first(where:{$0.id==position?.display}) {
            position=screen.position(panel.frame,side:nil,previous:position)
        }
        restore()
    }

    func down(at point:CGPoint) {
        if tucked {reveal()}
        lastInteraction=CACurrentMediaTime();previewing=false;roaming=false
        refresh()
        let interrupted=animating
        stopMovement()
        drag=Drag(start:point,frame:panel.frame,interrupted:interrupted,side:position?.side,lastPoint:point)
    }

    func move(to point:CGPoint) {
        guard var state=drag else{return}
        let dx=point.x-state.start.x,dy=point.y-state.start.y
        guard state.moved || dx*dx+dy*dy>=9 else{return}
        state.moved=true
        let raw=state.frame.offsetBy(dx:dx,dy:dy)
        if let side=state.side,let current=screens.first(where:{$0.id==position?.display}),
           !current.frame.contains(point) || side.distance(raw,in:current.visible)>options.release {
            state.side=nil
        }
        state.lastPoint=point
        drag=state
        guard let screen=PetScreen.choose(screens,rect:raw,mouse:point) else{return}
        let rect=screen.tracking(raw,mouse:point,among:screens,width:width)
        if panel.frame.size != rect.size {panel.setFrame(rect,display:true)}
        else if panel.frame.origin != rect.origin {panel.setFrameOrigin(rect.origin)}
    }

    func up(at point:CGPoint) {
        guard drag != nil else{return}
        move(to:point)
        guard let state=drag else{return}
        drag=nil
        let next=desktop()
        guard state.moved else {
            if next != screens {restore(on:next)}
            else if state.interrupted,let position,let screen=screens.first(where:{$0.id==position.display}) {
                place(position,on:screen,animated:true)
            }
            return
        }
        guard let screen=PetScreen.choose(next,rect:panel.frame,mouse:point) else{screens=[];return}
        screens=next
        let frame=screen.constrain(panel.frame,width:width,mouse:point)
        let keeping=screen.id==position?.display ? state.side : nil
        let side=screen.attachment(frame,keeping:keeping,options:options)
        let saved=screen.position(frame,side:side,previous:position)
        place(saved,on:screen,animated:true)
        tuckRequested=side != nil
        lastInteraction=CACurrentMediaTime()
    }


    /// App opts in; legacy geometry callers and tests stay deterministic.
    func enableDesktopLife(idle:@escaping ()->Bool, occupied:@escaping ()->[CGRect]?=WindowDock.windowGeometry, skin:@escaping ()->Bool={false}, automatic:Bool=true) {
        idleCheck=idle;self.occupied=occupied;self.skin=skin;automaticLife=automatic
        lifeTimer?.invalidate()
        lastPointer=NSEvent.mouseLocation;lastInteraction=CACurrentMediaTime()
        let timer=Timer(timeInterval:0.25,repeats:true){[weak self] _ in self?.lifeTick()}
        timer.tolerance=0.05
        if automatic {RunLoop.main.add(timer,forMode:.common);lifeTimer=timer}
        tuckRequested=position?.side != nil
    }
    func setLifeEnabled(_ enabled:Bool) {
        prefs.set(enabled,forKey:"dock.life");lastInteraction=CACurrentMediaTime()
        if !enabled {reveal()} else {tuckRequested=position?.side != nil}
    }
    func menuOpened(){menuDepth=1;lastInteraction=CACurrentMediaTime()}
    func menuClosed(){menuDepth=max(0,menuDepth-1);lastInteraction=CACurrentMediaTime()}
    func hideAll(){if autonomous {cancelAuto()};hiddenExplicitly=true;stopMovement();panel.orderOut(nil);tab?.orderOut(nil);tucked=false;previewing=false}
    func reveal(){
        if autonomous {cancelAuto()}
        hiddenExplicitly=false;lastInteraction=CACurrentMediaTime();tuckRequested=position?.side != nil;previewing=false
        if tucked {tucked=false;tab?.orderOut(nil);restore()}
        panel.orderFrontRegardless()
    }
    @objc private func tabClicked(){reveal()}
    func tuck(force:Bool=false){
        guard (force || idleCheck?() == true),!hiddenExplicitly,!dragging,(force || menuDepth==0),let saved=position,
              let screen=screens.first(where:{$0.id==saved.display}) else{return}
        stopMovement()
        let anchor=screen.restore(saved,width:width,options:options)
        let side=edge(saved,screen)
        let tiny=tab ?? NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        if tab==nil {
            tiny.isReleasedWhenClosed=false;tiny.hidesOnDeactivate=false;tiny.level = .floating
            tiny.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
            tiny.isOpaque=false;tiny.backgroundColor = .clear;tiny.hasShadow=false
            let button=LifeSpriteButton(title:"鲸",target:self,action:#selector(tabClicked))
            button.bezelStyle = .rounded;button.toolTip="大肥鱼 · 悬停预览，点击召回"
            if let image=headImage(){button.image=image;button.imagePosition = .imageOnly;button.imageScaling = .scaleProportionallyUpOrDown}
            tiny.contentView=button;tab=tiny;tabButton=button
        }
        peekAnimation?.invalidate();peekAnimation=nil;retreatAt=nil
        tiny.ignoresMouseEvents=false
        tabButton?.pose=nil;tabButton?.sprite=nil;tabButton?.walk=nil
        tabButton?.isBordered=true
        tabButton?.layer?.setAffineTransform(.identity)
        if let image=headImage(){tabButton?.image=image;tabButton?.imagePosition = .imageOnly}
        tiny.setFrame(DesktopSpace.tabFrame(anchor,side:side,on:screen),display:true)
        tabButton?.title="鲸";blockedReason="waiting_peek"
        // A separate recall tab avoids AppKit clamping or spilling a partially
        // off-screen full-size window onto a neighbouring physical display.
        panel.orderOut(nil);tiny.orderFrontRegardless();tucked=true;previewing=false
        lastRoam=CACurrentMediaTime();nextPeek=lastRoam+Double.random(in:DesktopSpace.peekInterval)
    }
    private func cancelAuto(){
        routeEpoch=UUID()
        stopMovement()
        peekAnimation?.invalidate();peekAnimation=nil;retreatAt=nil
        if let home=autoHome {position=home;restore()}
        autoHome=nil;autoGoal=nil;autoSegment=0;peekOnly=false;autoLookUntil=0;peekFrame=nil;peekManual=false;previewing=false
        tucked=false;tuck(force:true)
    }
    private func startAutoRun(){
        guard let goal=autoGoal,let home=autoHome,let screen=screens.first(where:{$0.id==home.display}) else{cancelAuto();return}
        guard let tab,QWalkRig.assetsReady else{cancelAuto();blockedReason="q_walk_assets_missing";return}
        peekOnly=false;panel.orderOut(nil)
        peekAnimation?.invalidate();peekAnimation=nil;retreatAt=nil
        // Never show or move the piano room while the small character walks.
        tab.ignoresMouseEvents=true;tabButton?.isBordered=false
        tabButton?.sprite=nil;tabButton?.pose=nil
        tabButton?.wantsLayer=true
        let start=goal.start
        tab.setFrame(start,display:true);tab.orderFrontRegardless()
        let motion=QWalkRig.RouteMotion(goal)
        let began=CACurrentMediaTime()
        autoSegment=0;routeCheckAt=began
        tabButton?.walk=motion.frame(at:0).pose
        walkBegan=began;direction=0
        let timer=Timer(timeInterval:1.0/60,repeats:true){[weak self] timer in
            guard let self,self.movement===timer else{timer.invalidate();return}
            let now=CACurrentMediaTime()
            // More frequent geometry/user-activity recheck while actually
            // traversing, but never capture pixels or inspect window contents.
            if self.automaticLife,now-self.routeCheckAt>=0.12 {
                self.routeCheckAt=now;self.lifeTick()
                guard self.movement===timer else{return}
            }
            let elapsed=min(motion.duration,now-began),frame=motion.frame(at:elapsed)
            self.autoSegment=frame.segment
            tab.setFrame(CGRect(origin:frame.origin,size:start.size),display:true)
            self.tabButton?.walk=frame.pose
            if elapsed>=motion.duration {
                self.stopMovement();self.autoGoal=nil;self.autoHome=nil
                self.place(goal.position,on:screen);self.tucked=false;self.tuck(force:true)
            }
        }
        movement=timer;roaming=true
        RunLoop.main.add(timer,forMode:.common)
    }
    // Explicit preview responds immediately, while automated peeking remains
    // conditional on a trustworthy empty head region and no user activity.
    func previewLife(pointerOverride:CGPoint?=nil){
        guard lifeEnabled,idleCheck?()==true else{blockedReason="busy_or_disabled";return}
        guard !autonomous else{return}
        if !tucked {tuck(force:true)}
        guard tucked else{return}
        _=beginPeek(manual:true,pointer:pointerOverride ?? NSEvent.mouseLocation)
    }
    private func beginPeek(manual:Bool,pointer:CGPoint)->Bool{
        guard let home=position,let screen=screens.first(where:{$0.id==home.display}),let tab else{return false}
        let anchor=screen.restore(home,width:width,options:options)
        let side=edge(home,screen)
        let small=DesktopSpace.tabFrame(anchor,side:side,on:screen,expanded:true)
        let blocked=occupied?()
        if !manual {
            guard let blocked else{blockedReason="window_geometry_unavailable";return false}
            guard DesktopSpace.clear(small,in:screen,blocked:blocked,pointer:pointer) else{blockedReason="head_region_occupied";return false}
        }
        autoHome=home;peekOnly=true;peekManual=manual;peekFrame=small
        autoGoal=nil
        let epoch=UUID();routeEpoch=epoch
        if let blocked {
            let width=self.width,options=self.options
            // Immutable geometry snapshot: the graph never runs on the audio
            // or UI thread. Test fixtures can choose a synchronous planner.
            if automaticLife {
                blockedReason="planning_route"
                routeQueue.async { [weak self] in
                    let route=DesktopSpace.idleRoute(from:anchor,side:side,on:screen,blocked:blocked,pointer:pointer,width:width,options:options)
                    DispatchQueue.main.async { [weak self] in
                        guard let self,self.routeEpoch==epoch,self.peekOnly,self.retreatAt==nil else{return}
                        self.autoGoal=route;self.blockedReason=route == nil ? "peek_only_no_safe_path":"peeking_path_ready"
                    }
                }
            } else {
                autoGoal=DesktopSpace.idleRoute(from:anchor,side:side,on:screen,blocked:blocked,pointer:pointer,width:width,options:options)
                blockedReason=autoGoal == nil ? "peek_only_no_safe_path":"peeking_path_ready"
            }
        } else {blockedReason="peek_only_no_safe_path"}
        peekBegan=CACurrentMediaTime();peekSide=side;retreatAt=nil
        autoLookUntil=peekBegan+0.36+Double.random(in:DesktopSpace.lookInterval)
        panel.setFrame(anchor,display:false);panel.orderOut(nil)
        tabButton?.sprite=bodyImage()
        tabButton?.isBordered=false
        tab.setFrame(small,display:true);updatePeek(now:peekBegan)
        tab.orderFrontRegardless()
        peekAnimation?.invalidate()
        let timer=Timer(timeInterval:1.0/30,repeats:true){[weak self] _ in self?.updatePeek(now:CACurrentMediaTime())}
        RunLoop.main.add(timer,forMode:.common);peekAnimation=timer
        return true
    }
    private func updatePeek(now:Double) {
        guard peekOnly,let tab else{return}
        let p:Double
        if let retreatAt {p=1-min(1,max(0,(now-retreatAt)/0.32))}
        else {p=min(1,max(0,(now-peekBegan)/0.36))}
        tabButton?.pose=DesktopSpace.peekPose(side:peekSide,size:tab.frame.size,progress:p,age:max(0,now-peekBegan))
    }
    func lifeTick(nowOverride:Double?=nil,pointerOverride:CGPoint?=nil,typingOverride:Bool?=nil,buttonsOverride:Bool?=nil){
        guard !hiddenExplicitly,lifeEnabled,idleCheck != nil else{blockedReason=hiddenExplicitly ? "hidden_by_user":"disabled";return}
        let now=nowOverride ?? CACurrentMediaTime(),pointer=pointerOverride ?? NSEvent.mouseLocation
        let moved=hypot(pointer.x-lastPointer.x,pointer.y-lastPointer.y)>3
        // Read only key-down age, never capture the keystroke or typed content.
        let typing=typingOverride ?? (CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:.keyDown)<1.0)
        let pressed=buttonsOverride ?? (NSEvent.pressedMouseButtons != 0)
        if moved || typing || pressed {lastInteraction=now}
        lastPointer=pointer
        if autonomous {
            guard menuDepth==0,!dragging,idleCheck?()==true,
                  let home=autoHome,let screen=screens.first(where:{$0.id==home.display}) else{
                cancelAuto();blockedReason="busy";return
            }
            if !peekManual && (moved || typing || pressed) {cancelAuto();blockedReason="user_activity";return}
            if peekOnly {
                updatePeek(now:now)
                if let retreatAt,now-retreatAt>=0.32 {cancelAuto();blockedReason="peek_finished_no_safe_path";return}
                if !peekManual {
                    guard let blocked=occupied?(),let head=peekFrame,
                          DesktopSpace.clear(head,in:screen,blocked:blocked,pointer:pointer) else{cancelAuto();blockedReason="head_region_occupied";return}
                }
                if now>=autoLookUntil,retreatAt==nil {
                    // Re-evaluate the complete starting rectangle and swept path before enlarging.
                    if let goal=autoGoal,let blocked=occupied?(),
                       DesktopSpace.routeClear(goal,on:screen,blocked:blocked,pointer:pointer),!reduceMotion() {
                        peekManual=false;startAutoRun()
                    } else {retreatAt=now;blockedReason="retreating_no_safe_path"}
                }
                return
            }
            guard let blocked=occupied?(),let goal=autoGoal,let tab,DesktopSpace.routeClear(goal,on:screen,blocked:blocked,pointer:pointer,segment:autoSegment,current:tab.frame.origin) else{
                cancelAuto();blockedReason="path_changed";return
            }
            return
        }
        guard menuDepth==0,!dragging else{blockedReason="interaction";return}
        guard idleCheck?()==true else{
            if roaming {stopMovement()}
            blockedReason="audio_or_dialogue_active"
            return
        }
        if tucked {
            if tab?.frame.contains(pointer)==true,tab?.isVisible==true {
                if !previewing {
                    previewing=true
                    if let position,let screen=screens.first(where:{$0.id==position.display}) {
                        let anchor=screen.restore(position,width:width,options:options)
                        tab?.setFrame(DesktopSpace.tabFrame(anchor,side:edge(position,screen),on:screen,expanded:true),display:true)
                    }
                }
                blockedReason="hover_preview"
            } else if previewing {
                if let position,let screen=screens.first(where:{$0.id==position.display}) {
                    let anchor=screen.restore(position,width:width,options:options)
                    tab?.setFrame(DesktopSpace.tabFrame(anchor,side:edge(position,screen),on:screen),display:true)
                }
                previewing=false
            } else if now>=nextPeek,now-lastInteraction>5 {
                nextPeek=now+Double.random(in:DesktopSpace.peekInterval)
                _=beginPeek(manual:false,pointer:pointer)
            }
            return
        }
        guard panel.isVisible else{return}
        guard !animating, now-lastInteraction>5, !panel.frame.insetBy(dx:-24,dy:-24).contains(pointer) else{blockedReason="waiting_idle";return}
        if tuckRequested || position?.side != nil {tuckRequested=false;tuck();return}
        // Free placement remains stationary while being used; after a long
        // quiet interval hide at the nearest edge rather than slide a full piano.
        if now-lastRoam>18 {tuck()}
    }
    static func windowGeometry()->[CGRect]? {
        // CoreGraphics exposes on-screen bounds and owner PID even without screen-recording
        // permission on supported systems. Do not request permissions or capture pixels.
        // If metadata is missing/incomplete, fail closed instead of claiming empty space.
        let screens=NSScreen.screens
        guard let main=screens.first,
              let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else{return nil}
        let pid=ProcessInfo.processInfo.processIdentifier
        let displays=screens.map(\.frame)
        var rects=[CGRect]()
        for row in rows {
            guard let owner=row[kCGWindowOwnerPID as String] as? NSNumber else{return nil}
            if owner.int32Value==pid {continue}
            if let alpha=row[kCGWindowAlpha as String] as? NSNumber,alpha.doubleValue<=0.01 {continue}
            guard let bounds=row[kCGWindowBounds as String] as? [String:Any],
                  let rect=CGRect(dictionaryRepresentation:bounds as CFDictionary) else{return nil}
            if !rect.isEmpty {
                let local=CGRect(x:rect.minX,y:main.frame.maxY-rect.maxY,width:rect.width,height:rect.height)
                let layer=(row[kCGWindowLayer as String] as? NSNumber)?.intValue
                // Resolve bundle ID only for the precise layer and display-sized
                // candidate; a localized process name is never used as proof.
                if layer==20,displays.contains(local),
                   DesktopSpace.isSyntheticDockWindow(bundleID:NSRunningApplication(processIdentifier:owner.int32Value)?.bundleIdentifier,
                                                      layer:layer,bounds:local,displays:displays) {continue}
                rects.append(local)
            }
        }
        return rects
    }

    private func stopMovement() {
        movement?.invalidate()
        movement=nil
        roaming=false
    }

    private func place(_ saved:PetPosition,on screen:PetScreen,animated:Bool=false,walk:Bool=false) {
        stopMovement()
        let target=screen.restore(saved,width:width,options:options)
        // Commit the destination once. Never persist an intermediate animation frame.
        position=saved
        saved.save(target.origin,to:prefs)
        let start=panel.frame
        guard start != target else{return}
        guard animated, !reduceMotion() else {panel.setFrame(target,display:true);return}
        let began=CACurrentMediaTime()
        let timer=Timer(timeInterval:1.0/60,repeats:true) { [weak self] timer in
            guard let self, self.movement === timer else{timer.invalidate();return}
            let t=min(1,(CACurrentMediaTime()-began)/(walk ? 1.8:0.16))
            let u=1-(1-t)*(1-t)*(1-t)
            func step(_ a:CGFloat,_ b:CGFloat)->CGFloat { (a+(b-a)*u).rounded() }
            let current=t>=1 ? target : CGRect(x:step(start.minX,target.minX),y:step(start.minY,target.minY),
                                                width:step(start.width,target.width),height:step(start.height,target.height))
            if self.panel.frame != current {self.panel.setFrame(current,display:true)}
            if t>=1 {self.stopMovement()}
        }
        movement=timer;roaming=walk
        RunLoop.main.add(timer,forMode:.common)
    }
}
