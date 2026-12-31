import AppKit

/// Distance-driven two-link leg rig for the authorized local full-body Q asset.
/// Pixels of torso, skirt, tail, upper/lower legs and shoes remain independent.
enum QWalkRig {
    struct Foot {let sole:CGPoint;let stance:Bool;let angle:CGFloat;let cycle:Int}
    struct Leg {let hip,knee,ankle:CGPoint;let foot:Foot}
    struct Pose {
        let left,right:Leg;let drop,lean,skirt,tail,hide:CGFloat
        let direction:CGPoint;let arrival:DockSide
    }
    static let sourceGround:CGFloat=824
    static let sourceScale:CGFloat=0.126
    static func smooth(_ t:CGFloat)->CGFloat{let u=min(1,max(0,t));return u*u*(3-2*u)}
    static func travelProgress(_ t:Double)->CGFloat {smooth(CGFloat((t-0.12)/0.70))}
    static func pose(distance:CGFloat,progress:Double,direction:CGPoint,arrival:DockSide,scale:CGFloat=sourceScale)->Pose {
        let d=max(0.001,hypot(direction.x,direction.y))
        let axis=CGPoint(x:direction.x/d,y:-direction.y/d)
        let stride:CGFloat=110+85*abs(axis.x),stance:CGFloat=0.58
        let phase=distance/(max(0.001,scale)*stride)
        let settle=smooth(CGFloat((progress-0.82)/0.12))
        func foot(_ x:CGFloat,_ shift:CGFloat)->Foot {
            let ph=(phase+shift).truncatingRemainder(dividingBy:1)
            let cycle=Int(floor(phase+shift))
            let planted=ph<stance
            let swing=max(0,(ph-stance)/(1-stance))
            let travel=planted ? (stance/2-ph)*stride : (-stance/2+stance*smooth(swing))*stride
            // On a stance foot, derivative of local position is minus world travel.
            // Swing lifts the actual shoe; settle only lowers the airborne shoe.
            let lift=planted ? 0:sin(.pi*swing)*42*(1-settle)
            let a=planted ? 0:sin(.pi*swing)*0.18*axis.x*(1-settle)
            return Foot(sole:CGPoint(x:x+travel*axis.x,y:sourceGround+travel*axis.y-lift),stance:planted || settle>=1,angle:a,cycle:cycle)
        }
        let lf=foot(230,0),rf=foot(291,0.5)
        return makePose(left:lf,right:rf,phase:phase,progress:progress,axis:axis,arrival:arrival)
    }
    private static func makePose(left lf:Foot,right rf:Foot,phase:CGFloat,progress:Double,axis:CGPoint,arrival:DockSide)->Pose {
        let settle=smooth(CGFloat((progress-0.82)/0.12))
        let prep=sin(.pi*min(1,max(0,CGFloat(progress/0.12))))*(progress<0.12 ? 1:0)
        let lean=axis.x*(0.04*sin(phase*2 * .pi)-prep*0.045)
        // Keep both joints reachable, including vertical projected ground travel.
        let ankleL=CGPoint(x:lf.sole.x,y:lf.sole.y-56),ankleR=CGPoint(x:rf.sole.x,y:rf.sole.y-56)
        let maxReach:CGFloat=164
        var hipY:CGFloat=618+prep*9+3*sin(phase*4 * .pi)*(1-settle)
        for (a,x) in [(ankleL,220.0),(ankleR,297.0)] {
            let dx=min(140,abs(a.x-x))
            hipY=max(hipY,a.y-sqrt(maxReach*maxReach-dx*dx))
        }
        func leg(_ x:CGFloat,_ f:Foot,_ ankle:CGPoint)->Leg {
            let h=CGPoint(x:x,y:hipY)
            let dx=ankle.x-h.x,dy=ankle.y-h.y
            let length=max(1,hypot(dx,dy))
            let a:CGFloat=82,b:CGFloat=84
            let along=(a*a-b*b+length*length)/(2*length)
            let bend=sqrt(max(0,a*a-along*along))
            let forward=axis.x<0 ? -1.0:1.0
            let k=CGPoint(x:h.x+dx/length*along+dy/length*bend*forward,
                          y:h.y+dy/length*along-dx/length*bend*forward)
            return Leg(hip:h,knee:k,ankle:ankle,foot:f)
        }
        return Pose(left:leg(220,lf,ankleL),right:leg(297,rf,ankleR),
                    drop:hipY-606,lean:lean,
                    skirt:0.035*sin(phase*2 * .pi-0.65)*axis.x,
                    tail:0.09*sin(phase*2 * .pi-1.3)*axis.x,
                    hide:smooth(CGFloat((progress-0.94)/0.06)),direction:axis,arrival:arrival)
    }
    /// Stop at each corner. Transfer one foot at a time while the other
    /// stays planted in desktop space; the small window remains stationary.
    static func turnPose(from:Pose,to:Pose,progress:CGFloat)->Pose {
        let t=min(1,max(0,progress))
        func transfer(_ a:Foot,_ b:Foot,_ u:CGFloat)->Foot {
            if u<=0 {return a};if u>=1 {return b}
            let k=smooth(u),lift=sin(.pi*u)*17
            return Foot(sole:CGPoint(x:a.sole.x+(b.sole.x-a.sole.x)*k,y:a.sole.y+(b.sole.y-a.sole.y)*k-lift),
                        stance:false,angle:sin(.pi*u)*0.09,cycle:-1)
        }
        let lf=transfer(from.left.foot,to.left.foot,t*2)
        let rf=transfer(from.right.foot,to.right.foot,(t-0.5)*2)
        let blend=smooth(t)
        let x=from.direction.x+(to.direction.x-from.direction.x)*blend,y=from.direction.y+(to.direction.y-from.direction.y)*blend
        let axis=hypot(x,y)>0.1 ? CGPoint(x:x,y:y):to.direction
        return makePose(left:lf,right:rf,phase:0,progress:0.94,axis:axis,arrival:to.arrival)
    }
    struct RouteMotion {
        let route:DesktopSpace.IdleRoute
        let durations:[Double]
        let scale:CGFloat
        let turnDuration:Double=0.46
        init(_ route:DesktopSpace.IdleRoute){
            self.route=route
            scale=sourceScale*min(route.start.width/96,route.start.height/120)
            durations=zip(route.points,route.points.dropFirst()).map{a,b in
                let d=hypot(b.x-a.x,b.y-a.y)
                // Walk short sections, jog longer ones. Peak around 70pt/s.
                let speed:Double=d>150 ? 43:30
                return max(1.25,Double(d)/speed+0.35)
            }
        }
        var duration:Double{durations.reduce(0,+)+Double(max(0,durations.count-1))*turnDuration}
        struct Frame {let origin:CGPoint;let pose:Pose;let segment:Int}
        func vector(_ i:Int)->CGPoint{CGPoint(x:route.points[i+1].x-route.points[i].x,y:route.points[i+1].y-route.points[i].y)}
        // Acceleration and deceleration ramps with an extended constant-speed
        // middle: unlike cubic easing, avoids sprint spikes on longer routes.
        static func progress(_ t:Double)->CGFloat {
            let u=min(1,max(0,(t-0.12)/0.70)),r=0.12
            let area:Double
            if u<r{area=u*u/(2*r)}
            else if u>1-r{let v=1-u;area=1-r-v*v/(2*r)}
            else{area=u-r/2}
            return CGFloat(area/(1-r))
        }
        func segmentPose(_ i:Int,_ t:Double)->Frame {
            let v=vector(i),d=hypot(v.x,v.y),p=Self.progress(t)
            let progress=i==durations.count-1 ? t:min(0.94,t)
            let pose=QWalkRig.pose(distance:d*p,progress:progress,direction:v,arrival:route.position.side ?? .right,scale:scale)
            return Frame(origin:CGPoint(x:route.points[i].x+v.x*p,y:route.points[i].y+v.y*p),pose:pose,segment:i)
        }
        func frame(at elapsed:Double)->Frame {
            var time=max(0,elapsed)
            for i in durations.indices {
                if time<=durations[i] || i==durations.count-1 {return segmentPose(i,min(1,time/durations[i]))}
                time-=durations[i]
                if time<turnDuration {
                    let a=segmentPose(i,1),b=segmentPose(i+1,0)
                    return Frame(origin:a.origin,pose:QWalkRig.turnPose(from:a.pose,to:b.pose,progress:CGFloat(time/turnDuration)),segment:i+1)
                }
                time-=turnDuration
            }
            return segmentPose(durations.count-1,1)
        }
    }
    private static let images:[String:CGImage] = {
        let names=["torso","skirt","tail","left-upper","left-lower","left-shoe","right-upper","right-lower","right-shoe"]
        let root=Bundle.main.resourceURL?.appendingPathComponent("QWalk") ?? URL(fileURLWithPath:"Assets/QWalk")
        var result=[String:CGImage]()
        for name in names {
            let first=root.appendingPathComponent(name+".png")
            let url=FileManager.default.fileExists(atPath:first.path) || Bundle.main.bundleURL.pathExtension=="app" ? first:URL(fileURLWithPath:"Assets/QWalk/"+name+".png")
            if let source=CGImageSourceCreateWithURL(url as CFURL,nil),let image=CGImageSourceCreateImageAtIndex(source,0,nil){result[name]=image}
        }
        return result
    }()
    static var assetsReady:Bool{images.count==9}
    static func shoeRasterSole(_ name:String,_ leg:Leg)->CGFloat? {
        guard let image=images[name+"-shoe"],
              let c=CGContext(data:nil,width:496,height:864,bitsPerComponent:8,bytesPerRow:496*4,
                              space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return nil}
        c.clear(CGRect(x:0,y:0,width:496,height:864))
        c.translateBy(x:0,y:864);c.scaleBy(x:1,y:-1)
        let source=CGPoint(x:name=="left" ? 230:291,y:768)
        c.translateBy(x:leg.ankle.x,y:leg.ankle.y);c.rotate(by:leg.foot.angle)
        c.translateBy(x:-source.x,y:-source.y)
        c.translateBy(x:0,y:864);c.scaleBy(x:1,y:-1)
        c.draw(image,in:CGRect(x:0,y:0,width:496,height:864))
        let bytes=c.data!.assumingMemoryBound(to:UInt8.self)
        // CGContext bitmap scanlines are top-to-bottom here. Measure actual
        // alpha silhouette, not a mathematically assumed shoe contact point.
        var last=0
        for y in 0..<864 {for x in 0..<496 where bytes[(y*496+x)*4+3]>32 {last=max(last,y)}}
        return CGFloat(last+1)
    }
    static func draw(in c:CGContext,bounds:CGRect,pose:Pose) {
        guard assetsReady else{return}
        c.saveGState();defer{c.restoreGState()}
        c.clip(to:bounds)
        let s=min(bounds.width/96,bounds.height/120)*sourceScale
        c.translateBy(x:bounds.midX,y:bounds.maxY-(bounds.height-864*s)/2)
        c.scaleBy(x:s,y:-s)
        let exit:CGFloat=900*pose.hide
        switch pose.arrival {
        case .left:c.translateBy(x:-exit,y:0)
        case .right:c.translateBy(x:exit,y:0)
        case .top:c.translateBy(x:0,y:-exit)
        case .bottom:c.translateBy(x:0,y:exit)
        }
        c.translateBy(x:-248,y:0)
        // Raw transparent source layers, always in the authored 496x864 canvas.
        func raw(_ name:String){
            guard let image=images[name] else{return}
            c.saveGState();c.translateBy(x:0,y:864);c.scaleBy(x:1,y:-1)
            c.interpolationQuality = .high
            c.draw(image,in:CGRect(x:0,y:0,width:496,height:864));c.restoreGState()
        }
        func hinge(_ name:String,at source:CGPoint,to dest:CGPoint,angle:CGFloat){
            c.saveGState();c.translateBy(x:dest.x,y:dest.y);c.rotate(by:angle);c.translateBy(x:-source.x,y:-source.y)
            raw(name);c.restoreGState()
        }
        func segment(_ name:String,rawA:CGPoint,rawB:CGPoint,a:CGPoint,b:CGPoint){
            let rawLength=hypot(rawB.x-rawA.x,rawB.y-rawA.y)
            let actual=hypot(b.x-a.x,b.y-a.y)
            let angle=atan2(b.y-a.y,b.x-a.x)-atan2(rawB.y-rawA.y,rawB.x-rawA.x)
            c.saveGState();c.translateBy(x:a.x,y:a.y);c.rotate(by:angle);c.scaleBy(x:actual/rawLength,y:actual/rawLength)
            c.translateBy(x:-rawA.x,y:-rawA.y);raw(name);c.restoreGState()
        }
        hinge("tail",at:CGPoint(x:193,y:606),to:CGPoint(x:193,y:606+pose.drop),angle:pose.tail)
        func leg(_ name:String,_ l:Leg,hip:CGFloat,knee:CGFloat,ankle:CGFloat){
            let h=CGPoint(x:hip,y:606),k=CGPoint(x:knee,y:687),a=CGPoint(x:ankle,y:768)
            segment(name+"-upper",rawA:h,rawB:k,a:l.hip,b:l.knee)
            segment(name+"-lower",rawA:k,rawB:a,a:l.knee,b:l.ankle)
            hinge(name+"-shoe",at:a,to:l.ankle,angle:l.foot.angle)
        }
        if pose.direction.x<0 {
            leg("right",pose.right,hip:297,knee:298,ankle:291)
            leg("left",pose.left,hip:220,knee:220,ankle:230)
        } else {
            leg("left",pose.left,hip:220,knee:220,ankle:230)
            leg("right",pose.right,hip:297,knee:298,ankle:291)
        }
        hinge("skirt",at:CGPoint(x:248,y:441),to:CGPoint(x:248,y:441+pose.drop),angle:pose.skirt)
        hinge("torso",at:CGPoint(x:248,y:606),to:CGPoint(x:248,y:606+pose.drop),angle:pose.lean)
    }
}
