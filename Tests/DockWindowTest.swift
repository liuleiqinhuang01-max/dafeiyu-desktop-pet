import AppKit
import QuartzCore

@main enum DockWindowTest {
    static func check(_ value:Bool, _ description:String="",line:Int=#line) {
        if !value {print("FAIL at DockWindowTest.swift:\(line)",description);fflush(stdout);exit(1)}
    }
    static func main() {
        _=NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let real=PetScreen.desktop()
        guard let screen=real.first else{print("No screen available");exit(2)}
        let area=screen.visible
        print("Physical screens:",real.count,"primary:",screen.frame,"visible:",area,"scale:",screen.scale)
        check(area.width>=540 && area.height>=425)
        let domain="local.tide.panel.test."+UUID().uuidString
        let prefs=UserDefaults(suiteName:domain)!
        defer {prefs.removePersistentDomain(forName:domain)}
        let panel=NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false
        panel.hidesOnDeactivate=false
        panel.isOpaque=false
        panel.hasShadow=false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents=true
        var screens=real
        var instant=false
        let start=CGPoint(x:area.minX+74,y:area.minY+68)
        prefs.set(NSStringFromPoint(start),forKey:"origin")
        func controller(_ width:CGFloat=310)->WindowDock {
            WindowDock(panel,prefs:prefs,width:width,desktop:{screens},reduceMotion:{instant})
        }
        var dock=controller()
        panel.orderFrontRegardless()
        defer {panel.orderOut(nil)}
        check(panel.isVisible && panel.frame.origin==start,"migration \(panel.frame)")
        let w=panel.frame.width,h=panel.frame.height
        let center=CGPoint(x:area.midX-w/2,y:area.midY-h/2)
        func point(_ side:DockSide,_ gap:CGFloat)->CGPoint {
            switch side {
            case .left:return CGPoint(x:area.minX+gap,y:center.y)
            case .right:return CGPoint(x:area.maxX-w-gap,y:center.y)
            case .top:return CGPoint(x:center.x,y:area.maxY-h-gap)
            case .bottom:return CGPoint(x:center.x,y:area.minY+gap)
            }
        }
        func drag(_ origin:CGPoint, release:Bool=true) {
            let mouse=CGPoint(x:origin.x+w/2,y:origin.y+h/2)
            dock.down(at:CGPoint(x:panel.frame.midX,y:panel.frame.midY))
            dock.move(to:mouse)
            check(!dock.animating && dock.dragging)
            check(abs(panel.frame.minX-origin.x)<=1 && abs(panel.frame.minY-origin.y)<=1,"tracking \(panel.frame) \(origin)")
            if release {dock.up(at:mouse)}
        }
        func settle(_ side:DockSide?=nil) {
            let end=CACurrentMediaTime()+0.75
            var last=panel.frame
            var steps=0
            while dock.animating && CACurrentMediaTime()<end {
                RunLoop.main.run(until:Date().addingTimeInterval(0.006))
                let frame=panel.frame
                if let side {
                    let current=side.distance(frame,in:area)
                    let previous=side.distance(last,in:area)
                    let goal=CGFloat(dock.options.margin)
                    check(current<=max(previous,goal) && current>=min(previous,goal),"overshoot \(previous) \(current)")
                }
                if last != frame {steps+=1}
                check(area.contains(frame),"outside \(frame)")
                last=frame
            }
            check(!dock.animating && !dock.dragging)
            check(dock.position?.side==side)
            if let side {
                let gap=side.distance(panel.frame,in:area)
                check(gap==CGFloat(dock.options.margin),"\(side) \(gap) \(panel.frame)")
                print("settled",side.rawValue,"gap",gap,"steps",steps)
            }
        }
        var animated=0
        for side in DockSide.allCases+DockSide.allCases.reversed() {
            drag(center)
            settle()
            drag(point(side,23))
            check(dock.animating)
            if panel.frame.origin != point(side,8) {animated+=1}
            check(PetPosition.load(prefs)?.side==side)
            settle(side)
            drag(point(side,35))
            settle(side)
            let rest=panel.frame
            dock.down(at:CGPoint(x:rest.midX,y:rest.midY))
            dock.up(at:CGPoint(x:rest.midX+1,y:rest.midY))
            check(panel.frame==rest && !dock.animating,"click: \(rest) → \(panel.frame), target \(screen.restore(dock.position!,width:w,options:dock.options)), animating \(dock.animating)")
            drag(point(side,37))
            settle()
        }
        check(animated==8)
        print("PASS four sides forward + reverse, monotone animation, no motion on click, release at 37 pt")
        drag(point(.left,24))
        RunLoop.main.run(until:Date().addingTimeInterval(0.04))
        drag(center)
        settle()
        let stopped=panel.frame
        RunLoop.main.run(until:Date().addingTimeInterval(0.22))
        check(panel.frame==stopped)
        instant=true
        drag(point(.top,15))
        check(!dock.animating)
        settle(.top)
        var options=dock.options
        options.margin=12
        options.distance=40
        dock.configure(options)
        let pinned=panel.frame
        for width:CGFloat in [488,596,720,310] {
            dock.resize(width)
            check(area.contains(panel.frame))
            check(abs(panel.frame.midX-area.midX)<=1 && DockSide.top.distance(panel.frame,in:area)==12)
        }
        check(panel.frame==pinned)
        panel.setFrameOrigin(start)
        dock=controller()
        check(panel.frame==pinned && dock.options==options)
        options.enabled=false
        dock.configure(options)
        check(panel.frame==pinned && dock.position?.side==nil)
        drag(point(.right,3))
        settle()
        check(DockSide.right.distance(panel.frame,in:area)==3)
        dock=controller()
        check(!dock.options.enabled && DockSide.right.distance(panel.frame,in:area)==3)
        options.enabled=true
        dock.configure(options)
        check(dock.position?.side==nil)
        dock.reset()
        check(dock.position?.side==nil && panel.frame==screen.home(310))
        print("PASS interrupted animation, reduce-motion, 4 sizes, preferences, free mode, reset")
        let narrower=PetScreen(id:screen.id,frame:screen.frame,visible:area.insetBy(dx:48,dy:40),scale:screen.scale)!
        drag(point(.right,39))
        screens=[narrower]
        dock.refresh()
        check(narrower.visible.contains(panel.frame) && DockSide.right.distance(panel.frame,in:narrower.visible)==12)
        screens=[]
        dock.refresh()
        screens=real
        dock.refresh()
        check(DockSide.right.distance(panel.frame,in:area)==12)
        // Inject a second logical display on the same WindowServer. The screen
        // rectangles are fixtures, the displayed NSPanel and timers are real.
        let secondary=PetScreen(id:"fixture",frame:screen.frame,visible:area.insetBy(dx:20,dy:30),scale:screen.scale)!
        screens=[secondary]
        dock.refresh()
        check(dock.position?.display=="fixture")
        dock.down(at:CGPoint(x:panel.frame.midX,y:panel.frame.midY))
        screens=real
        NotificationCenter.default.post(name:NSApplication.didChangeScreenParametersNotification,object:NSApp)
        check(!dock.dragging && dock.position?.display==screen.id && area.contains(panel.frame))
        check(dock.position?.side == .right)
        print("PASS simulated visible-frame changes, transient empty list and display removal during tracking")
        var idle=true
        dock.enableDesktopLife(idle:{idle},occupied:{nil},automatic:false)
        dock.tuck()
        check(dock.tucked && dock.hasRecallTab && !panel.isVisible && dock.logicallyVisible)
        dock.lifeTick()
        check(dock.tucked && dock.hasRecallTab,"no permission keeps recall tab")
        dock.reveal()
        check(!dock.tucked && !dock.hasRecallTab && panel.isVisible)
        idle=false
        dock.tuck()
        check(panel.isVisible && !dock.tucked,"busy must not hide")
        idle=true
        dock.tuck()
        dock.hideAll()
        check(!dock.logicallyVisible && !dock.hasRecallTab)
        dock.reveal()
        check(panel.isVisible && !dock.tucked)
        dock.setLifeEnabled(false)
        print("PASS real recall panel: tuck, unavailable metadata, reveal, busy guard, hide all")
        // Real AppKit panel, injected clock and pointer only. Verify the exact
        // recalled-attached state that formerly never re-tucked on idle.
        dock.setLifeEnabled(true)
        drag(point(.left,12));settle(.left)
        dock.tuck(force:true);dock.reveal()
        let far=CGPoint(x:area.maxX-5,y:area.maxY-5)
        let t=CACurrentMediaTime()
        dock.lifeTick(nowOverride:t+1,pointerOverride:far,typingOverride:false,buttonsOverride:false)
        dock.lifeTick(nowOverride:t+8,pointerOverride:far,typingOverride:false,buttonsOverride:false)
        check(dock.tucked && dock.hasRecallTab && !panel.isVisible,"recalled side must re-tuck")
        dock.previewLife()
        check(dock.lifeState=="peeking" && !panel.isVisible && dock.hasRecallTab,"manual peek shows head, not full pet even without window metadata")
        dock.lifeTick(nowOverride:t+12,pointerOverride:far,typingOverride:false,buttonsOverride:false)
        dock.lifeTick(nowOverride:t+13,pointerOverride:far,typingOverride:false,buttonsOverride:false)
        check(dock.lifeState=="tucked" && !panel.isVisible,"no safe path returns to hidden")
        dock.reveal()
        idle=false
        dock.lifeTick(nowOverride:t+20,pointerOverride:far,typingOverride:false,buttonsOverride:false)
        check(panel.isVisible && !dock.tucked,"busy condition prevents auto tuck")
        print("PASS recalled attached idle re-tuck, immediate head-only peek, no-geometry shrink, busy guard")
        // Real view frames from our portrait drawing, not a screen capture.
        idle=true;instant=true
        for side in DockSide.allCases {
            dock.reveal();drag(point(side,12));settle(side)
            dock.tuck(force:true)
            let time=CACurrentMediaTime()
            dock.previewLife(pointerOverride:far)
            let first=dock.idleSpritePixels()!
            let firstPose=dock.idleSpritePose!
            dock.lifeTick(nowOverride:time+0.2,pointerOverride:far,typingOverride:false,buttonsOverride:false)
            let middle=dock.idleSpritePixels()!,middlePose=dock.idleSpritePose!
            dock.lifeTick(nowOverride:time+0.8,pointerOverride:far,typingOverride:false,buttonsOverride:false)
            let open=dock.idleSpritePixels()!
            check(first.0 != middle.0 && middle.0 != open.0,"real sprite pixels change per edge")
            check(first.1 < open.1 && middle.1 < open.1,"portrait progressively reveals")
            let sign=side == .left || side == .bottom ? -1.0:1.0
            let a=side == .left || side == .right ? firstPose.offset.x:firstPose.offset.y
            let b=side == .left || side == .right ? middlePose.offset.x:middlePose.offset.y
            check(a*sign>0 && abs(b)<abs(a),"edge direction")
            dock.lifeTick(nowOverride:time+4,pointerOverride:far,typingOverride:false,buttonsOverride:false)
            dock.lifeTick(nowOverride:time+4.15,pointerOverride:far,typingOverride:false,buttonsOverride:false)
            let retract=dock.idleSpritePixels()!
            check(retract.0 != open.0 && retract.1 < open.1,"return animation shrinks visible portrait")
            dock.lifeTick(nowOverride:time+5,pointerOverride:far,typingOverride:false,buttonsOverride:false)
            check(dock.tucked && !panel.isVisible && dock.hasRecallTab)
            print("PASS edge portrait",side.rawValue,"opaque pixels",first.1,middle.1,open.1,retract.1)
        }
        // Only a 130-point edge corridor is empty: full piano cannot fit,
        // but small independent character can walk inside it.
        let corridorBlock=CGRect(x:area.minX+130,y:area.minY,width:area.width-130,height:area.height)
        var obstacles=[corridorBlock]
        dock.enableDesktopLife(idle:{idle},occupied:{obstacles},skin:{true},automatic:false)
        dock.reveal();drag(point(.left,12));settle(.left);dock.tuck(force:true)
        let old=dock.position!,before=dock.idleWindowFrame!
        check(corridorBlock.intersects(panel.frame),"fixture deliberately blocks hidden piano")
        instant=false
        var time=CACurrentMediaTime()
        dock.previewLife(pointerOverride:far)
        dock.lifeTick(nowOverride:time+4,pointerOverride:far,typingOverride:false,buttonsOverride:false)
        check(dock.lifeState=="walking" && !panel.isVisible && dock.hasRecallTab)
        check(dock.idleWindowFrame!.width==96 && dock.idleWindowFrame!.height==120)
        var frames=Set<CGFloat>()
        while dock.animating {
            RunLoop.main.run(until:Date().addingTimeInterval(0.02))
            check(!panel.isVisible,"main piano must stay hidden during every walk frame")
            if let frame=dock.idleWindowFrame {frames.insert(frame.minY);check(!corridorBlock.intersects(frame))}
        }
        check(frames.count>5 && dock.tucked && dock.hasRecallTab && !panel.isVisible)
        check(dock.position != old && dock.idleWindowFrame != before)
        check(PetPosition.load(prefs)?.display==screen.id && PetPosition.load(prefs)?.y==dock.position?.y)
        let moved=dock.position!
        dock.reveal()
        check(panel.isVisible && dock.position==moved,"manual reveal restores completed anchor")
        print("PASS independent 96x120 sprite walks",frames.count,"positions, main hidden, new anchor persisted")
        dock.tuck(force:true)
        time=CACurrentMediaTime();dock.previewLife(pointerOverride:far)
        dock.lifeTick(nowOverride:time+4,pointerOverride:far,typingOverride:false,buttonsOverride:false)
        if dock.lifeState=="walking" {
            obstacles=[area]
            dock.lifeTick(nowOverride:time+4.1,pointerOverride:far,typingOverride:false,buttonsOverride:false)
            check(dock.tucked && !panel.isVisible && dock.position==moved,"new obstruction cancels without committing partial route")
            print("PASS new obstruction returns to old safe edge")
        }

        // Real small panel traverses a bent route around a barrier on its
        // original edge. The entire main piano rectangle remains hidden.
        instant=true;dock.reveal();drag(point(.left,12));settle(.left)
        let startFigure=DesktopSpace.idleFigureFrame(panel.frame,side:.left,on:screen)
        let obstacle=CGRect(x:area.minX,y:startFigure.maxY+22,width:115,height:75)
        obstacles=[obstacle,CGRect(x:area.minX+290,y:area.minY,width:area.width-290,height:area.height),
                   CGRect(x:area.minX,y:area.minY,width:290,height:startFigure.minY-area.minY-20)]
        dock.tuck(force:true);instant=false
        time=CACurrentMediaTime();dock.previewLife(pointerOverride:far)
        guard let planned=dock.idlePlannedRoute else{check(false,"no bent route found");return}
        let config=DesktopSpace.Clearance(screen:screen,size:planned.start.size,blocked:obstacles,pointer:far)
        check(!config.segment(planned.start.origin,planned.target.origin),"direct route really blocked")
        check(planned.points.count>=3 && planned.distance>180 && planned.distance<=DesktopSpace.maxRoamDistance)
        dock.lifeTick(nowOverride:time+4,pointerOverride:far,typingOverride:false,buttonsOverride:false)
        check(dock.lifeState=="walking")
        var actualDistance:CGFloat=0,previous=planned.start.origin,maxX=previous.x,observed=0
        var realFootLock:CGFloat=0,realPairs=0
        var previousFeet:[(cycle:Int,world:CGPoint,segment:Int)?]=[nil,nil]
        while dock.animating {
            RunLoop.main.run(until:Date().addingTimeInterval(0.02))
            check(!panel.isVisible)
            if dock.lifeState=="walking",let frame=dock.idleWindowFrame {
                check(DesktopSpace.clear(frame,in:screen,blocked:obstacles,pointer:far),"no occupied overlap during bent route")
                actualDistance+=hypot(frame.minX-previous.x,frame.minY-previous.y);previous=frame.origin
                maxX=max(maxX,frame.minX);observed+=1
                guard let pose=dock.idleWalkPose else{check(false,"real Q gait pose present");return}
                let scale=QWalkRig.sourceScale*min(frame.width/96,frame.height/120)
                for (i,foot) in [pose.left.foot,pose.right.foot].enumerated() {
                    if foot.stance {
                        let world=CGPoint(x:frame.minX+foot.sole.x*scale,y:frame.minY-foot.sole.y*scale)
                        if let old=previousFeet[i],old.cycle==foot.cycle,old.segment==dock.idleRouteSegment {
                            realFootLock=max(realFootLock,hypot(world.x-old.world.x,world.y-old.world.y));realPairs+=1
                        }
                        previousFeet[i]=(foot.cycle,world,dock.idleRouteSegment)
                    } else {previousFeet[i]=nil}
                }
            }
        }
        check(dock.tucked && dock.position?.side==planned.position.side && dock.position?.y==planned.position.y)
        check(observed>50 && actualDistance>180 && maxX>area.minX+100)
        print("PASS real bent path",planned.points.count,"waypoints, actual",actualDistance,"points, frames",observed)
        check(realPairs>100 && realFootLock<1.5,"AppKit frame-rounding foot-lock tolerance")
        print("PASS actual NSPanel stance pairs",realPairs,"max world delta including AppKit point rounding",realFootLock)
        // Measure the production motion schedule's foot world locks across
        // moving segments and its planted-foot turn at each stationary waypoint.
        let motion=QWalkRig.RouteMotion(planned)
        var maxLock:CGFloat=0,turnLock:CGFloat=0,stancePairs=0,turnPairs=0
        var prevFrame:QWalkRig.RouteMotion.Frame?
        for tick in 0...Int(ceil(motion.duration*120)) {
            let f=motion.frame(at:Double(tick)/120)
            if let old=prevFrame {
                let stationary=hypot(f.origin.x-old.origin.x,f.origin.y-old.origin.y)<0.000001
                for (a,b) in [(old.pose.left.foot,f.pose.left.foot),(old.pose.right.foot,f.pose.right.foot)] where a.stance && b.stance {
                    let x1=old.origin.x+a.sole.x*motion.scale,y1=old.origin.y-a.sole.y*motion.scale
                    let x2=f.origin.x+b.sole.x*motion.scale,y2=f.origin.y-b.sole.y*motion.scale
                    let error=hypot(x2-x1,y2-y1)
                    if old.segment==f.segment && a.cycle==b.cycle {maxLock=max(maxLock,error);stancePairs+=1}
                    if stationary,a.cycle==b.cycle {turnLock=max(turnLock,error);turnPairs+=1}
                }
            }
            prevFrame=f
        }
        check(stancePairs>30 && turnPairs>15 && maxLock<0.015 && turnLock<0.015,"footing remains fixed during actual segment/turn schedule")
        print("PASS route stance locks",stancePairs,"max",maxLock,"stationary turn pairs",turnPairs,"max",turnLock)
        print("Window bounds metadata available:",WindowDock.windowGeometry() != nil,
              "screen capture authorization:",CGPreflightScreenCaptureAccess())


    }
}
