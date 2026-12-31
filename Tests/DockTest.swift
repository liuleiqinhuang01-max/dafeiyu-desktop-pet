import Foundation
import CoreGraphics

@main enum DockTest {
    static func main() throws {
        let base=CGRect(x:0,y:0,width:1440,height:960)
        let main=PetScreen(id:"laptop",frame:base,visible:CGRect(x:0,y:68,width:1440,height:854),scale:2)!
        let aux=PetScreen(id:"left",frame:CGRect(x:-1280,y:-250,width:1280,height:780),
                          visible:CGRect(x:-1200,y:-250,width:1200,height:752))!
        let tiny=PetScreen(id:"narrow",frame:CGRect(x:0,y:960,width:284,height:700),
                           visible:CGRect(x:0,y:960,width:284,height:664))!
        let low=PetScreen(id:"short",frame:CGRect(x:-1024,y:800,width:1024,height:320),
                          visible:CGRect(x:-1024,y:800,width:1024,height:274))!
        let changed=PetScreen(id:"laptop",frame:base,visible:CGRect(x:72,y:0,width:1368,height:922))!
        let screens=[main,aux,tiny,low]
        let seam=CGRect(x:-100,y:80,width:488,height:366)
        precondition(PetScreen.choose(screens,rect:seam)==main)
        precondition(PetScreen.choose(screens,rect:seam,mouse:CGPoint(x:-2,y:120))==aux)
        precondition(PetScreen.choose(screens,rect:seam,mouse:CGPoint(x:0,y:120))==main)
        precondition(PetScreen(id:"empty",frame:base,visible:.zero)==nil)
        precondition(PetScreen(id:"cross",frame:base,visible:aux.visible)==nil)
        var options=DockOptions()
        let widths:[CGFloat]=[310,488,596,720]
        var cases=0
        for s in screens+[changed] {
            for w in widths {
                let home=s.home(w)
                precondition(s.visible.contains(home))
                for x:CGFloat in [0,0.19,0.5,0.93,1] {
                    for y:CGFloat in [0,0.42,1] {
                        for m in DockOptions.margins {
                            options.margin=m
                            for side in DockSide.allCases.map({Optional($0)})+[nil] {
                                let p=PetPosition(display:s.id,side:side,x:x,y:y)
                                let rect=s.restore(p,width:w,options:options)
                                precondition(s.visible.contains(rect))
                                let saved=s.position(rect,side:side,previous:p)
                                precondition(s.restore(saved,width:w,options:options)==rect)
                                if let side {
                                    let extent=(side == .left || side == .right) ? s.visible.width-rect.width:s.visible.height-rect.height
                                    let error=abs(side.distance(rect,in:s.visible)-min(CGFloat(m),extent/2))
                                    precondition(error<=0.5)
                                }
                                cases+=1
                            }
                        }
                    }
                }
            }
        }
        print("PASS \(cases) fits and round trips, 4 sizes, menu bar/Dock changes, negative and vertical displays, 1x/2x")
        let a=main.visible
        for d in DockOptions.distances {
            options.distance=d
            for side in DockSide.allCases {
                func offset(_ gap:CGFloat)->CGRect {
                    var rect=CGRect(x:400,y:300,width:488,height:366)
                    switch side {
                    case .left:rect.origin.x=a.minX+gap
                    case .right:rect.origin.x=a.maxX-488-gap
                    case .top:rect.origin.y=a.maxY-366-gap
                    case .bottom:rect.origin.y=a.minY+gap
                    }
                    return rect
                }
                let threshold=CGFloat(d)
                precondition(main.attachment(offset(threshold),keeping:nil,options:options)==side)
                precondition(main.attachment(offset(threshold+0.5),keeping:nil,options:options)==nil)
                precondition(main.attachment(offset(options.release),keeping:side,options:options)==side)
                precondition(main.attachment(offset(options.release+0.5),keeping:side,options:options)==nil)
                options.enabled=false
                precondition(main.attachment(offset(0),keeping:side,options:options)==nil)
                options.enabled=true
            }
        }
        let corner=CGRect(x:0,y:68,width:488,height:366)
        precondition(main.attachment(corner,keeping:.bottom,options:options) == .bottom)
        precondition(main.attachment(corner,keeping:.left,options:options) == .left)
        precondition(main.attachment(corner,keeping:nil,options:options) == .left)
        let narrow=tiny.constrain(seam,width:720,mouse:CGPoint(x:90,y:990))
        precondition(tiny.visible.contains(narrow) && narrow.width==284)
        let narrowTop=CGRect(x:0,y:tiny.visible.maxY-215,width:284,height:213)
        precondition(tiny.attachment(narrowTop,keeping:.left,options:options) == .top)
        let shortTravel=CGRect(x:0,y:0,width:520,height:800)
        let tight=PetScreen(id:"tight",frame:shortTravel,visible:shortTravel)!
        precondition(tight.attachment(CGRect(x:32,y:100,width:488,height:366),keeping:.left,options:options) == .right)
        precondition(main.tracking(seam,mouse:CGPoint(x:15,y:140),among:screens,width:488)==seam)
        let aboveSeam=seam.offsetBy(dx:0,dy:460)
        precondition(main.tracking(aboveSeam,mouse:CGPoint(x:15,y:640),among:screens,width:488).minX==0)
        let outside=CGRect(x:1220,y:5,width:488,height:366)
        precondition(main.visible.contains(main.tracking(outside,mouse:CGPoint(x:1360,y:100),among:screens,width:488)))
        print("PASS side thresholds, hysteresis, corner ties, disabled free mode and cross-screen fit")
        let domain="local.tide.dock.test."+UUID().uuidString
        let prefs=UserDefaults(suiteName:domain)!
        defer {prefs.removePersistentDomain(forName:domain)}
        precondition(DockOptions(prefs)==DockOptions())
        prefs.set(-10,forKey:"dock.margin")
        prefs.set(1024,forKey:"dock.distance")
        precondition(DockOptions(prefs)==DockOptions())
        options.enabled=false
        options.save(prefs)
        precondition(DockOptions(prefs)==options)
        let p=main.position(corner,side:.left)
        p.save(corner.origin,to:prefs)
        precondition(PetPosition.load(prefs)?.side == .left)
        prefs.set("{80, 92}",forKey:"origin")
        precondition(PetPosition.load(prefs)==nil)
        prefs.set(Data([0,1]),forKey:"dock.position.v1")
        precondition(PetPosition.load(prefs)==nil)
        print("PASS isolated preferences, malformed settings, older release moved the pet")
    }
}
