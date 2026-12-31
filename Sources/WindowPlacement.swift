import Foundation
import CoreGraphics

enum DockSide:String, Codable, CaseIterable {
    case left, right, top, bottom

    func distance(_ rect:CGRect, in area:CGRect)->CGFloat {
        switch self {
        case .left:   return rect.minX-area.minX
        case .right:  return area.maxX-rect.maxX
        case .top:    return area.maxY-rect.maxY
        case .bottom: return rect.minY-area.minY
        }
    }
}

struct DockOptions:Equatable {
    static let distances=[12,24,40], margins=[0,8,12]
    var enabled=true
    var distance=24
    var margin=8
    var release:CGFloat { CGFloat(distance+12) }

    init() {}
    init(_ prefs:UserDefaults) {
        if let flag=prefs.object(forKey:"dock.enabled") as? Bool { enabled=flag }
        if let d=prefs.object(forKey:"dock.distance") as? Int, Self.distances.contains(d) {distance=d}
        if let m=prefs.object(forKey:"dock.margin") as? Int, Self.margins.contains(m) {margin=m}
    }
    func save(_ prefs:UserDefaults) {
        prefs.set(enabled,forKey:"dock.enabled")
        prefs.set(distance,forKey:"dock.distance")
        prefs.set(margin,forKey:"dock.margin")
    }
}

// Absolute coordinates are only for migration to/from previous versions.
// x and y are fractions of the travel left after subtracting the panel size.
struct PetPosition:Codable, Equatable {
    var display:String
    var side:DockSide?
    var x,y:CGFloat
    var legacyOrigin:String?

    static func load(_ prefs:UserDefaults)->PetPosition? {
        guard let data=prefs.data(forKey:"dock.position.v1"),
              let value=try? JSONDecoder().decode(Self.self,from:data),
              (0...1).contains(value.x),(0...1).contains(value.y),
              value.legacyOrigin==prefs.string(forKey:"origin") else{return nil}
        return value
    }
    func save(_ origin:CGPoint, to prefs:UserDefaults) {
        var copy=self
        let string=NSStringFromPoint(origin)
        copy.legacyOrigin=string
        if let data=try? JSONEncoder().encode(copy) {
            prefs.set(data,forKey:"dock.position.v1")
            prefs.set(string,forKey:"origin")
        }
    }
}

struct PetScreen:Equatable {
    let id:String
    let frame,visible:CGRect
    let scale:CGFloat

    init?(id:String, frame:CGRect, visible:CGRect, scale:CGFloat=1) {
        let safe=frame.intersection(visible)
        guard !safe.isNull, !safe.isInfinite, safe.width>=1, safe.height>=1 else{return nil}
        // AppKit rounds a borderless NSPanel to whole screen points even on
        // Retina. Round the bounds inward so no control crosses a safe edge.
        let left=ceil(safe.minX), bottom=ceil(safe.minY)
        guard floor(safe.maxX)>left, floor(safe.maxY)>bottom else{return nil}
        self.id=id;self.frame=frame
        self.visible=CGRect(x:left,y:bottom,width:floor(safe.maxX)-left,height:floor(safe.maxY)-bottom)
        self.scale=max(1,scale)
    }

    // Prefer the mouse's screen on release. Legacy positions can straddle a seam.
    static func choose(_ screens:[Self], rect:CGRect, mouse:CGPoint?=nil)->Self? {
        if let mouse,let hit=screens.first(where:{$0.frame.contains(mouse)}) {return hit}
        func area(_ screen:Self)->CGFloat {
            let slice=screen.frame.intersection(rect)
            return slice.isNull ? 0 : slice.width*slice.height
        }
        return screens.max{area($0)<area($1)}
    }

    func size(for width:CGFloat)->CGSize {
        let w=floor(min(width,visible.width,visible.height*4/3))
        return CGSize(width:w,height:min(visible.height,(w*0.75).rounded()))
    }

    private func fitted(_ origin:CGPoint, size:CGSize, inside limits:CGRect?=nil)->CGRect {
        let area=limits ?? visible
        func fit(_ a:CGFloat,_ lo:CGFloat,_ hi:CGFloat)->CGFloat {
            min(hi,max(lo,a.rounded()))
        }
        return CGRect(x:fit(origin.x,area.minX,area.maxX-size.width),
                      y:fit(origin.y,area.minY,area.maxY-size.height),
                      width:size.width,height:size.height)
    }

    func home(_ width:CGFloat)->CGRect {
        let size=size(for:width)
        return fitted(CGPoint(x:visible.maxX-size.width-12,y:visible.minY+6),size:size)
    }

    func position(_ rect:CGRect, side:DockSide?, previous:PetPosition?=nil)->PetPosition {
        let dx=visible.width-rect.width, dy=visible.height-rect.height
        let x=dx>0 ? (rect.minX-visible.minX)/dx : previous?.x ?? 0.5
        let y=dy>0 ? (rect.minY-visible.minY)/dy : previous?.y ?? 0.5
        return PetPosition(display:id,side:side,x:min(1,max(0,x)),y:min(1,max(0,y)))
    }

    func restore(_ position:PetPosition, width:CGFloat, options:DockOptions)->CGRect {
        let size=size(for:width)
        let dx=visible.width-size.width, dy=visible.height-size.height
        let margin=CGFloat(options.margin)
        var x=dx*position.x, y=dy*position.y
        if options.enabled,let side=position.side {
            switch side {
            case .left: x=min(dx/2,margin)
            case .right: x=dx-min(dx/2,margin)
            case .bottom: y=min(dy/2,margin)
            case .top: y=dy-min(dy/2,margin)
            }
        }
        return fitted(CGPoint(x:visible.minX+x,y:visible.minY+y),size:size)
    }

    func constrain(_ rect:CGRect, width:CGFloat, mouse:CGPoint?=nil)->CGRect {
        let size=size(for:width)
        var origin=rect.origin
        if let mouse,rect.size != size,rect.width>0,rect.height>0 {
            // Keep the grabbed part of the character under the pointer when resizing across displays.
            origin.x+=(mouse.x-rect.minX)*(1-size.width/rect.width)
            origin.y+=(mouse.y-rect.minY)*(1-size.height/rect.height)
        }
        return fitted(origin,size:size)
    }

    // Only relax the boundary at a shared seam under the pointer. A second
    // display must not open the outer edges of the first one.
    func tracking(_ raw:CGRect, mouse:CGPoint, among screens:[PetScreen], width:CGFloat)->CGRect {
        let rect=constrain(raw,width:width,mouse:mouse)
        var left=visible.minX,right=visible.maxX,bottom=visible.minY,top=visible.maxY
        for other in screens where other.id != id && other.frame.intersects(raw) {
            if mouse.y>=other.visible.minY && mouse.y<other.visible.maxY {
                if other.frame.maxX==frame.minX {left=other.visible.minX}
                if other.frame.minX==frame.maxX {right=other.visible.maxX}
            }
            if mouse.x>=other.visible.minX && mouse.x<other.visible.maxX {
                if other.frame.maxY==frame.minY {bottom=other.visible.minY}
                if other.frame.minY==frame.maxY {top=other.visible.maxY}
            }
        }
        guard rect.size==raw.size else{return rect}
        return fitted(raw.origin,size:rect.size,inside:CGRect(x:left,y:bottom,width:right-left,height:top-bottom))
    }

    func attachment(_ rect:CGRect, keeping:DockSide?, options:DockOptions)->DockSide? {
        guard options.enabled else{return nil}
        if let side=keeping {
            let horizontal=side == .left || side == .right
            let travel=horizontal ? visible.width-rect.width : visible.height-rect.height
            if travel>0,side.distance(rect,in:visible)<=min(travel/2,options.release) {return side}
        }
        let eligible=DockSide.allCases.filter { side in
            let horizontal=side == .left || side == .right
            let travel=horizontal ? visible.width-rect.width : visible.height-rect.height
            return travel>0 && side.distance(rect,in:visible)<=CGFloat(options.distance)
        }
        return eligible.min{$0.distance(rect,in:visible)<$1.distance(rect,in:visible)}
    }
}

// Window geometry only: no title, content, process name or screenshot.
enum DesktopSpace {
    /// Dock's layer-20 transparent desktop backdrop can report alpha 1 and
    /// a full physical-screen rectangle. Exclude only that exact known case.
    /// A real Dock strip, widget, overlay or full-screen app remains occupied.
    static func isSyntheticDockWindow(bundleID:String?,layer:Int?,bounds:CGRect,displays:[CGRect])->Bool {
        guard bundleID=="com.apple.dock",layer==20,!bounds.isEmpty else{return false}
        return displays.contains(bounds)
    }

    static func clear(_ rect:CGRect, in screen:PetScreen, blocked:[CGRect], pointer:CGPoint)->Bool {
        screen.visible.contains(rect) && !rect.insetBy(dx:-12,dy:-12).contains(pointer) &&
            !blocked.contains{ $0.insetBy(dx:-8,dy:-8).intersects(rect) }
    }
    static func destination(from start:CGRect,on screen:PetScreen,blocked:[CGRect],pointer:CGPoint)->CGRect? {
        let v=screen.visible,size=start.size
        guard size.width<=v.width,size.height<=v.height else{return nil}
        let obstacles=blocked.filter{$0.intersects(v)}
        var xs=[v.minX,v.maxX-size.width,v.midX-size.width/2]
        var ys=[v.minY,v.maxY-size.height,v.midY-size.height/2]
        for r in obstacles {xs += [r.minX-size.width-9,r.maxX+9];ys += [r.minY-size.height-9,r.maxY+9]}
        xs += stride(from:v.minX,through:v.maxX-size.width,by:max(32,size.width/3)).map{$0}
        ys += stride(from:v.minY,through:v.maxY-size.height,by:max(32,size.height/3)).map{$0}
        var best:CGRect?,distance:CGFloat=0
        for x in xs where x>=v.minX && x+size.width<=v.maxX {
            for y in ys where y>=v.minY && y+size.height<=v.maxY {
                let r=CGRect(origin:CGPoint(x:x.rounded(),y:y.rounded()),size:size)
                guard clear(r,in:screen,blocked:obstacles,pointer:pointer) else{continue}
                let dx=r.midX-start.midX,dy=r.midY-start.midY,d=hypot(dx,dy)
                guard d>=40,d<=260,d>distance else{continue}
                // Conservative swept bounding rectangle: travel never crosses an occupied window or pointer.
                let sweep=start.union(r)
                guard clear(sweep,in:screen,blocked:obstacles,pointer:pointer) else{continue}
                best=r;distance=d
            }
        }
        return best
    }
    static let peekInterval:ClosedRange<Double> = 16...42
    static let lookInterval:ClosedRange<Double> = 1.4...2.4
    static func edgeDestination(from start:CGRect,on screen:PetScreen,blocked:[CGRect],pointer:CGPoint,margin:CGFloat)->(CGRect,DockSide)? {
        let v=screen.visible,w=start.width,h=start.height
        guard w<=v.width,h<=v.height else{return nil}
        var options=[(CGRect,DockSide)]()
        for side in DockSide.allCases {
            let horizontal=side == .top || side == .bottom
            let range=horizontal ? v.minX...max(v.minX,v.maxX-w):v.minY...max(v.minY,v.maxY-h)
            let startAxis=horizontal ? start.minX:start.minY
            for value in [range.lowerBound,range.upperBound,startAxis-160,startAxis-100,startAxis+100,startAxis+160] where range.contains(value) {
                let x=horizontal ? value:(side == .left ? v.minX+margin:v.maxX-w-margin)
                let y=horizontal ? (side == .bottom ? v.minY+margin:v.maxY-h-margin):value
                let r=CGRect(x:x,y:y,width:w,height:h)
                let d=hypot(r.midX-start.midX,r.midY-start.midY)
                guard d>=80,d<=240,clear(start.union(r),in:screen,blocked:blocked,pointer:pointer) else{continue}
                options.append((r,side))
            }
        }
        return options.max{hypot($0.0.midX-start.midX,$0.0.midY-start.midY)<hypot($1.0.midX-start.midX,$1.0.midY-start.midY)}
    }
    struct PeekPose {
        let offset:CGPoint,lean:CGFloat
    }
    // AppKit's local coordinates are y-up. The portrait always stays upright;
    // only the translation direction and a small tilt respond to the edge.
    static func peekPose(side:DockSide,size:CGSize,progress:Double,age:Double)->PeekPose {
        let t=min(1,max(0,progress)), eased=t*t*(3-2*t), hidden=CGFloat(1-eased)
        var x:CGFloat=0,y:CGFloat=0,lean:CGFloat=0
        switch side {
        case .left:x = -size.width*hidden;lean = -0.10*CGFloat(eased)
        case .right:x = size.width*hidden;lean = 0.10*CGFloat(eased)
        case .top:y = size.height*hidden
        case .bottom:y = -size.height*hidden
        }
        let settle=CGFloat(eased*eased),sway=CGFloat(sin(age*3.2))*settle
        if side == .left || side == .right {y += sway*1.8}
        else {x += sway*1.8;lean += sway*0.035}
        return PeekPose(offset:CGPoint(x:x,y:y),lean:lean)
    }
    struct IdleRoute {
        let start,target:CGRect
        let position:PetPosition
        /// Window origins, not character/foot positions. Includes start and goal.
        let points:[CGPoint]
        var distance:CGFloat {zip(points,points.dropFirst()).reduce(0){$0+hypot($1.0.x-$1.1.x,$1.0.y-$1.1.y)}}
    }
    static let maxRoamDistance:CGFloat=520
    /// Configuration-space obstacles: an origin is forbidden when the complete
    /// 96x120 window plus its safety margin would touch a real window/pointer.
    struct Clearance {
        let limits:CGRect
        let blocked:[CGRect]
        init(screen:PetScreen,size:CGSize,blocked:[CGRect],pointer:CGPoint) {
            let v=screen.visible
            limits=CGRect(x:v.minX,y:v.minY,width:max(0,v.width-size.width),height:max(0,v.height-size.height))
            self.blocked=blocked.filter{!$0.isEmpty && $0.insetBy(dx:-10,dy:-10).intersects(v)}.map{
                CGRect(x:$0.minX-size.width-9,y:$0.minY-size.height-9,width:$0.width+size.width+18,height:$0.height+size.height+18)
            }+[CGRect(x:pointer.x-size.width-13,y:pointer.y-size.height-13,width:size.width+26,height:size.height+26)]
        }
        func inLimits(_ p:CGPoint)->Bool{p.x>=limits.minX && p.x<=limits.maxX && p.y>=limits.minY && p.y<=limits.maxY}
        func contains(_ r:CGRect,_ p:CGPoint)->Bool{p.x>=r.minX && p.x<=r.maxX && p.y>=r.minY && p.y<=r.maxY}
        func point(_ p:CGPoint)->Bool{inLimits(p) && !blocked.contains{contains($0,p)}}
        // Slab intersection of a closed line segment and inflated rectangle.
        func hits(_ a:CGPoint,_ b:CGPoint,_ r:CGRect)->Bool{
            var lo:CGFloat=0,hi:CGFloat=1
            for (origin,delta,minimal,maximal) in [(a.x,b.x-a.x,r.minX,r.maxX),(a.y,b.y-a.y,r.minY,r.maxY)] {
                if abs(delta)<0.000001 {if origin<minimal || origin>maximal{return false};continue}
                let x=(minimal-origin)/delta,y=(maximal-origin)/delta
                lo=max(lo,min(x,y));hi=min(hi,max(x,y))
                if lo>hi{return false}
            }
            return true
        }
        func segment(_ a:CGPoint,_ b:CGPoint)->Bool {
            guard inLimits(a),inLimits(b) else{return false}
            return !blocked.contains{hits(a,b,$0)}
        }
    }
    static func routeClear(_ route:IdleRoute,on screen:PetScreen,blocked:[CGRect],pointer:CGPoint,
                           segment:Int=0,current:CGPoint?=nil)->Bool {
        guard segment>=0,segment<route.points.count-1 else{return false}
        let c=Clearance(screen:screen,size:route.start.size,blocked:blocked,pointer:pointer)
        var a=current ?? route.points[segment]
        for b in route.points.dropFirst(segment+1) {if !c.segment(a,b){return false};a=b}
        return true
    }
    static func idleFigureFrame(_ anchor:CGRect,side:DockSide,on screen:PetScreen)->CGRect {
        let v=screen.visible,scale=min(1,v.width/96,v.height/120)
        let w=floor(96*scale),h=floor(120*scale)
        let x=side == .left ? v.minX:(side == .right ? v.maxX-w:min(v.maxX-w,max(v.minX,anchor.midX-w/2)))
        let y=side == .bottom ? v.minY:(side == .top ? v.maxY-h:min(v.maxY-h,max(v.minY,anchor.midY-h/2)))
        return CGRect(x:x.rounded(),y:y.rounded(),width:w,height:h)
    }
    /// Plan using only the independently visible figure, not the hidden piano room.
    /// Goal stores a constrained piano anchor for later explicit recall while the
    /// small character and tab finish at the corresponding physical edge.
    static func idleRoute(from anchor:CGRect,side initial:DockSide,on screen:PetScreen,blocked:[CGRect],
                          pointer:CGPoint,width:CGFloat,options:DockOptions)->IdleRoute? {
        let start=idleFigureFrame(anchor,side:initial,on:screen)
        guard clear(start,in:screen,blocked:blocked,pointer:pointer) else{return nil}
        let v=screen.visible,w=anchor.width,h=anchor.height
        let clearance=Clearance(screen:screen,size:start.size,blocked:blocked,pointer:pointer)
        guard clearance.point(start.origin) else{return nil}
        struct Goal {let target:CGRect;let position:PetPosition;let direct:CGFloat}
        func dist(_ a:CGPoint,_ b:CGPoint)->CGFloat{hypot(a.x-b.x,a.y-b.y)}
        var goals=[Goal]()
        for side in DockSide.allCases {
            let horizontal=side == .top || side == .bottom
            let axis=horizontal ? anchor.midX:anchor.midY
            let lower=horizontal ? v.minX+w/2:v.minY+h/2
            let upper=horizontal ? v.maxX-w/2:v.maxY-h/2
            let candidates=[axis-480,axis-400,axis-320,axis-240,axis-160,axis-80,axis+80,axis+160,axis+240,axis+320,axis+400,axis+480,lower,upper]
            for center in candidates {
                let origin=CGPoint(x:horizontal ? center-w/2:(side == .left ? v.minX:v.maxX-w),
                                   y:horizontal ? (side == .bottom ? v.minY:v.maxY-h):center-h/2)
                let main=screen.constrain(CGRect(origin:origin,size:anchor.size),width:width)
                let pos=screen.position(main,side:side)
                let restored=screen.restore(pos,width:width,options:options)
                let target=idleFigureFrame(restored,side:side,on:screen)
                let direct=dist(start.origin,target.origin)
                guard direct>=55,direct<=maxRoamDistance,clearance.point(target.origin),
                      !goals.contains(where:{$0.target.origin==target.origin}) else{continue}
                goals.append(Goal(target:target,position:pos,direct:direct))
            }
        }
        guard !goals.isEmpty else{return nil}
        // Bounded visibility graph: nearest obstacle corners as turn candidates;
        // all obstacles (even those without candidate corners) still block lines.
        func nearby(_ r:CGRect)->CGFloat {
            let p=CGPoint(x:min(r.maxX,max(r.minX,start.minX)),y:min(r.maxY,max(r.minY,start.minY)))
            return dist(start.origin,p)
        }
        let obstacles=clearance.blocked.filter{nearby($0)<=maxRoamDistance}.sorted{nearby($0)<nearby($1)}
        var nodes=[start.origin]
        for r in obstacles.prefix(28) {
            let corners=[CGPoint(x:r.minX-2,y:r.minY-2),CGPoint(x:r.maxX+2,y:r.minY-2),
                         CGPoint(x:r.maxX+2,y:r.maxY+2),CGPoint(x:r.minX-2,y:r.maxY+2)]
            for p in corners where clearance.point(p) && dist(start.origin,p)<=maxRoamDistance && !nodes.contains(p) {nodes.append(p)}
        }
        let firstGoal=nodes.count
        nodes += goals.map(\.target.origin)
        // Dense deterministic Dijkstra; bounded nodes (~165) and route length.
        // Links use exact continuous segment collision, not endpoint-only tests.
        var best=[CGFloat](repeating:.infinity,count:nodes.count),prev=[Int](repeating:-1,count:nodes.count),visited=[Bool](repeating:false,count:nodes.count)
        best[0]=0
        for _ in 0..<nodes.count {
            guard let u=nodes.indices.filter({!visited[$0]}).min(by:{best[$0]<best[$1]}),best[u]<=maxRoamDistance else{break}
            visited[u]=true
            for j in nodes.indices where !visited[j] {
                let d=dist(nodes[u],nodes[j]),total=best[u]+d
                guard d>0.01,total<=maxRoamDistance,total<best[j],
                      clearance.segment(nodes[u],nodes[j]) else{continue}
                best[j]=total;prev[j]=u
            }
        }
        // Prefer meaningful displacement, then shortest route; a distant
        // winding route is not better than a nearby genuinely reachable edge.
        let reachable=goals.indices.filter{best[firstGoal+$0].isFinite}.sorted{
            goals[$0].direct-0.16*best[firstGoal+$0] > goals[$1].direct-0.16*best[firstGoal+$1]
        }
        for g in reachable {
            var index=firstGoal+g,list=[nodes[index]]
            while index != 0 && prev[index]>=0 {index=prev[index];list.append(nodes[index])}
            guard index==0 else{continue}
            let points=Array(list.reversed())
            // Bound turns/time. If the farther route is over-complex, try
            // the next reachable target rather than falsely declaring no path.
            if points.count>=2,points.count<=8 {
                return IdleRoute(start:start,target:goals[g].target,position:goals[g].position,points:points)
            }
        }
        return nil
    }
    static func tabFrame(_ anchor:CGRect,side:DockSide,on screen:PetScreen,expanded:Bool=false)->CGRect {
        let v=screen.visible
        let length:CGFloat=expanded ? 100:52,thin:CGFloat=expanded ? 88:34
        switch side {
        case .left,.right:
            let h=min(v.height,length)
            return CGRect(x:side == .left ? v.minX:v.maxX-min(thin,v.width),
                          y:min(v.maxY-h,max(v.minY,anchor.midY-h/2)),width:min(thin,v.width),height:h)
        case .top,.bottom:
            let w=min(length,v.width)
            return CGRect(x:min(v.maxX-w,max(v.minX,anchor.midX-w/2)),
                          y:side == .bottom ? v.minY:v.maxY-min(thin,v.height),width:w,height:min(thin,v.height))
        }
    }
}
