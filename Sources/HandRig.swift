import AppKit
import simd

// Units are points on the 720 × 540 stage. Local +x points toward the little finger.
// The perspective is orthographic. Bent fingers project shorter, never longer.
struct FingerRig {
    // One fixed model size, shared by rendering, the solver and collision checks.
    static let scale=1.15
    static let palmY=382.0
    static let roots=[pt(-23,0),pt(-11,5),pt(0,7),pt(10,5),pt(20,1)]
    static let bases=roots.map { pt($0.x*scale,$0.y*scale) }
    static let baseline:[[Double]] = [[23,21],[22,14,11],[24,15,12],[22,15,11],[19,13,10]]
    static let lengths=baseline.map { $0.map { $0*1.10*scale } }
    static let restDepth=[18.0,28,32,29,23].enumerated().map { i,y in (roots[i].y+(y-roots[i].y)*1.10)*scale }
    private static let limits:[ClosedRange<Double>] = [-33...3,-14...8,-7...7,-8...9,-6...24]
    static let lateral=limits.map { ($0.lowerBound*scale)...($0.upperBound*scale) }
    static let rest = [-32.0,-12,0,11,22].map { $0*scale }
    static func root(_ h:HandPose,_ i:Int)->P {
        pt(h.center+h.sign*bases[i].x,h.palm.y+bases[i].y)
    }
    static func canReach(_ h:HandPose)->Bool {
        for i in 0..<5 {
            let a=root(h,i), b=h.tips[i]
            let dx=(b.x-a.x)*h.sign, dy=b.y-a.y
            // Account only for roundoff when interpolating exact limit poses.
            let epsilon=1e-8
            guard dx>=lateral[i].lowerBound-epsilon, dx<=lateral[i].upperBound+epsilon, dy>=7,
                  hypot(dx,dy) <= lengths[i].reduce(0,+)-0.5 else {return false}
            if i>0 && (b.x-h.tips[i-1].x)*h.sign < 8-epsilon {return false}
        }
        return true
    }

    let joints:[SIMD3<Double>]
    init(_ hand:HandPose,_ i:Int) {
        let a=Self.root(hand,i), b=hand.tips[i], bones=Self.lengths[i]
        let base=SIMD3<Double>(a.x,a.y,0)
        let delta=SIMD3<Double>(b.x-a.x,b.y-a.y,0)
        let d=simd_length(delta)
        let axis=delta/max(0.0001,d)
        // Flexion happens entirely in the depth plane. All knuckles project
        // onto the root-to-tip axis, even in the middle of a fast transfer.
        let up=SIMD3<Double>(0,0,1)
        let p=bones[0], m=bones[1], q=bones.count==3 ? bones[2] : 0
        let curl=0.36 * sqrt(max(0,1-d/(p+m+q)))
        let distal=sqrt(m*m+q*q+2*m*q*cos(curl))
        // Solve the two-link triangle, then split the distal link at the DIP joint.
        let x=clamp((d*d+p*p-distal*distal)/(2*max(0.0001,d)),-p,p)
        let knuckle=base + axis*x + up*sqrt(max(0,p*p-x*x))
        let direction=simd_normalize(base+delta-knuckle)
        if q==0 {
            joints=[base,knuckle,knuckle+direction*m]
        } else {
            let angle=atan2(q*sin(curl),m+q*cos(curl))
            let normal=up*simd_dot(direction,axis)-axis*simd_dot(direction,up)
            let joint=knuckle + (direction*cos(angle)+normal*sin(angle))*m
            joints=[base,knuckle,joint,joint+(direction*cos(angle-curl)+normal*sin(angle-curl))*q]
        }
    }
}

extension Hands {
    // Solve a shared torso offset inside both arms' reach intervals. Crossing is
    // allowed. The planner rejects impossible endpoints before interpolation.
    var lean:Double {
        let low=max(-94,right.center+82-210,left.center-82-210)
        let high=min(94,right.center+82+210,left.center-82+210)
        return clamp((right.center+left.center)*0.29,low,high)
    }
}

struct ArmRig {
    let shoulder:P, elbow:P, wrist:P
    init(_ h:HandPose, lean:Double, t:Double, breathing:Double?=nil) {
        let roll=clamp(h.lift*0.16,-7,4)
        shoulder=pt(lean+h.sign*82,331+1.3*(breathing ?? sin(t*2.1))+roll)
        wrist=pt(h.center,h.palm.y-22*FingerRig.scale)
        let dx=wrist.x-shoulder.x,dy=wrist.y-shoulder.y
        // Projected bend shrinks as the arm extends. Bound each segment to
        // 119 points, including when reaching across the entire torso.
        let d=hypot(dx,dy)
        let bend=min(34,sqrt(max(0,119*119-d*d*0.25)))
        let side=h.sign*bend*0.72
        let down=bend*0.69
        let ax=dx/2,ay=dy/2
        let reach=max(hypot(ax+side,ay+down),hypot(ax-side,ay-down))
        let f=reach<=119 ? 1:clamp((119-d*0.5)/(reach-d*0.5),0,1)
        elbow=pt(shoulder.x+ax+side*f,shoulder.y+ay+down*f)
    }
}
