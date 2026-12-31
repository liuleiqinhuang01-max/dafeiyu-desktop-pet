import Foundation
import CoreGraphics
@main enum DesktopLifeTest {
    static func main(){
        let area=CGRect(x:0,y:40,width:1200,height:760)
        let screen=PetScreen(id:"primary",frame:CGRect(x:0,y:0,width:1200,height:840),visible:area)!
        let start=CGRect(x:8,y:100,width:300,height:225)
        let far=CGPoint(x:1100,y:700)
        precondition(DesktopSpace.clear(start,in:screen,blocked:[],pointer:far))
        precondition(!DesktopSpace.clear(start,in:screen,blocked:[start],pointer:far))
        precondition(!DesktopSpace.clear(start,in:screen,blocked:[],pointer:CGPoint(x:120,y:180)))
        precondition(DesktopSpace.destination(from:start,on:screen,blocked:[area],pointer:far)==nil)
        let goal=DesktopSpace.edgeDestination(from:start,on:screen,blocked:[],pointer:far,margin:8)!
        precondition(goal.0 != start && area.contains(goal.0))
        precondition(DesktopSpace.edgeDestination(from:start,on:screen,blocked:[area],pointer:far,margin:8)==nil)
        precondition(DesktopSpace.edgeDestination(from:start,on:screen,blocked:[],pointer:start.origin,margin:8)==nil)
        for s in DockSide.allCases {precondition(area.contains(DesktopSpace.tabFrame(start,side:s,on:screen)))}
        precondition(DesktopSpace.peekInterval.lowerBound>=15 && DesktopSpace.peekInterval.upperBound<=60)
        precondition(DesktopSpace.lookInterval.lowerBound>=1 && DesktopSpace.lookInterval.upperBound<=3)
        let strip=CGRect(x:130,y:40,width:1070,height:760)
        let route=DesktopSpace.idleRoute(from:start,side:.left,on:screen,blocked:[strip],pointer:far,width:300,options:DockOptions())!
        precondition(strip.intersects(start) && route.start.width==96 && route.start.height==120 && !strip.intersects(route.start.union(route.target)))
        precondition(DesktopSpace.idleRoute(from:start,side:.left,on:screen,blocked:[area],pointer:far,width:300,options:DockOptions())==nil)
        let physical=CGRect(x:0,y:0,width:1470,height:956)
        let secondary=CGRect(x:-1920,y:100,width:1920,height:1080)
        let displays=[physical,secondary]
        precondition(DesktopSpace.isSyntheticDockWindow(bundleID:"com.apple.dock",layer:20,bounds:physical,displays:displays))
        precondition(DesktopSpace.isSyntheticDockWindow(bundleID:"com.apple.dock",layer:20,bounds:secondary,displays:displays))
        precondition(!DesktopSpace.isSyntheticDockWindow(bundleID:"com.apple.dock",layer:20,bounds:CGRect(x:0,y:0,width:1470,height:65),displays:displays))
        precondition(!DesktopSpace.isSyntheticDockWindow(bundleID:"com.apple.dock",layer:20,bounds:physical.insetBy(dx:1,dy:1),displays:displays))
        precondition(!DesktopSpace.isSyntheticDockWindow(bundleID:"com.apple.dock",layer:0,bounds:physical,displays:displays))
        precondition(!DesktopSpace.isSyntheticDockWindow(bundleID:"com.apple.notificationcenterui",layer:20,bounds:physical,displays:displays))
        precondition(!DesktopSpace.isSyntheticDockWindow(bundleID:"com.example.fullscreen",layer:0,bounds:physical,displays:displays))
        precondition(!DesktopSpace.isSyntheticDockWindow(bundleID:nil,layer:20,bounds:physical,displays:displays))
        // With just the genuine Dock strip and a foreground window, a narrow
        // left-edge route remains possible. A real full-screen app still blocks.
        let local=PetScreen(id:"dock-regression",frame:physical,visible:CGRect(x:0,y:65,width:1470,height:858))!
        let anchor=CGRect(x:8,y:200,width:488,height:366)
        let realWindows=[CGRect(x:0,y:0,width:1470,height:65),CGRect(x:130,y:65,width:1340,height:858)]
        let pointer=CGPoint(x:1300,y:800)
        let withBackdrop=realWindows+[physical]
        precondition(DesktopSpace.idleRoute(from:anchor,side:.left,on:local,blocked:withBackdrop,pointer:pointer,width:488,options:DockOptions())==nil)
        precondition(DesktopSpace.idleRoute(from:anchor,side:.left,on:local,blocked:realWindows,pointer:pointer,width:488,options:DockOptions()) != nil)
        print("PASS exact synthetic Dock layer exclusion; real strip, widgets, floating/fullscreen apps retained")
        let barrier=CGRect(x:0,y:300,width:115,height:80)
        let maze=[barrier,CGRect(x:290,y:40,width:910,height:760),CGRect(x:0,y:40,width:290,height:44)]
        let mazeRoute=DesktopSpace.idleRoute(from:start,side:.left,on:screen,blocked:maze,pointer:far,width:300,options:DockOptions())!
        let config=DesktopSpace.Clearance(screen:screen,size:mazeRoute.start.size,blocked:maze,pointer:far)
        precondition(!config.segment(mazeRoute.start.origin,mazeRoute.target.origin),"direct line must really be blocked")
        precondition(mazeRoute.points.count>=3 && mazeRoute.distance>180 && mazeRoute.distance<=DesktopSpace.maxRoamDistance)
        precondition(DesktopSpace.routeClear(mazeRoute,on:screen,blocked:maze,pointer:far))
        precondition(!DesktopSpace.routeClear(mazeRoute,on:screen,blocked:maze+[area],pointer:far))
        let shortCorridor=[CGRect(x:130,y:40,width:1070,height:760),CGRect(x:0,y:40,width:130,height:90),CGRect(x:0,y:390,width:130,height:410)]
        let near=DesktopSpace.idleRoute(from:start,side:.left,on:screen,blocked:shortCorridor,pointer:far,width:300,options:DockOptions())!
        precondition(near.distance<180 && DesktopSpace.routeClear(near,on:screen,blocked:shortCorridor,pointer:far))
        print("PASS short corridor fallback",near.distance,"points")
        print("PASS continuous visibility route around blocked direct line",mazeRoute.points.count,"points",mazeRoute.distance,"points traveled")
        print("PASS geometry: swept clearance, pointer, fullscreen, safe edge and bounded peek timing")
    }
}
