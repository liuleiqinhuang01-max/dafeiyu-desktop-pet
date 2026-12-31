import AppKit

struct KeyboardFace: Equatable {
    let active: Int?, status: String, detail: String
    let listening: Bool, busy: Bool, keysOn: Bool, voiceOn: Bool
    let singing: Bool, accent: Bool, show: FingerChoice?, scoreKeys: Set<Int>
}

extension Pen {
    func sleeve(_ h:HandPose,_ t:Double,lean:Double,breathing:Double?=nil) {
        let rig=ArmRig(h,lean:lean,t:t,breathing:breathing)
        let a=rig.shoulder, e=rig.elbow, b=rig.wrist
        func along(_ p:P,_ q:P,_ u:Double)->P {pt(mix(p.x,q.x,u),mix(p.y,q.y,u))}
        let seam=CGMutablePath()
        seam.move(to:a)
        seam.addLine(to:along(a,e,0.45))
        seam.addQuadCurve(to:along(e,b,0.5),control:e)
        seam.addLine(to:b)
        let cloth=seam.copy(strokingWithWidth:34,lineCap:.round,lineJoin:.round,miterLimit:1)
        let top=min(a.y,b.y)-19, bottom=max(e.y,b.y)+18
        gradient(cloth,[0x958daf,0x615981,0x494267,0x302748],top,bottom,0x2b2747,2)
        c.saveGState();c.addPath(cloth);c.clip()
        group(0,-9){paint(seam,nil,0x82799e,1.6)}
        group(0,11){paint(seam,nil,0x393458,2.4)}
        c.restoreGState()
        // Gathered fabric folds follow the shoulder rather than forming a hinge.
        group(a.x,a.y,atan2(e.y-a.y,e.x-a.x)) {
            wash("M 12 -19 Q 0 -29 -10 -21 C -27 -19 -27 1 -19 12 Q -17 22 -7 21 Q 2 27 15 18 Q 21 13 19 6 Q 26 -6 18 -12 Q 18 -18 12 -19 Z",
                 [0x9b92b5,0x706688,0x473958],-23,19,0x362c51,1.5)
            stroke("M -12 -14 Q -2 -22 12 -13 M -17 -3 Q -3 -12 14 -6",0xb2a8c9,1.4)
            stroke("M 17 12 Q 7 17 -2 12 M 18 4 Q 13 7 7 6",0x534566,1.4)
            wash("M 15 -17 Q 23 -4 14 17 L 21 16 Q 28 -3 21 -17 Z",
                 [0x75678d,0x403859],-14,17,0x352c50,1.1)
            stroke("M 19 -16 Q 25 0 18 16",0xb6acc8,1.15)
        }
    }
    // The outline follows one projected axis. Flexion changes depth, never
    // lateral curvature. Tangents at both sides of the nail meet the rounded pad.
    private func digit(_ hand:HandPose,_ index:Int,_ down:Bool) {
        let joints=FingerRig(hand,index).joints
        let root=joints[0], pad=joints.last!
        let dx=pad.x-root.x, dy=pad.y-root.y
        let reach=hypot(dx,dy)
        let base=[5.6,5.15,5.2,5.0,4.4][index]*FingerRig.scale
        let tip=[4.15,3.75,3.8,3.65,3.15][index]*FingerRig.scale
        group(root.x,root.y,atan2(-dx,dy)) {
            let p=CGMutablePath()
            let low=reach-1.4
            let a=reach*0.34, b=reach*0.72
            p.move(to:pt(-base,-3))
            p.addCurve(to:pt(-tip,low),control1:pt(-base,a),control2:pt(-tip,b))
            p.addCurve(to:pt(0,reach+2),control1:pt(-tip,low+2.1),control2:pt(-tip*0.6,reach+2))
            p.addCurve(to:pt(tip,low),control1:pt(tip*0.6,reach+2),control2:pt(tip,low+2.1))
            p.addCurve(to:pt(base,-3),control1:pt(tip,b),control2:pt(base,a))
            gradient(p,[0xffe5dc,0xffe8de,0xffd4cc,0xf5bfc0],0,reach+2,0x84576b,1.35)
            let rim=CGMutablePath()
            rim.move(to:pt(base-1.3,2))
            rim.addCurve(to:pt(tip-1.15,low),control1:pt(base-1.4,a),control2:pt(tip-1.2,b))
            fade(0.38){paint(rim,nil,0xde93a0,1.25)}
            group(0,reach,0,tip/3.8,FingerRig.scale) {
                wash("M -2.3 -2.5 Q -2.2 -5.6 0 -5.6 Q 2.2 -5.6 2.3 -2.5 L 2.1 -0.2 Q 0 1 -2.1 -0.2 Z",
                     [0xf1aab0,0xffd3cd,0xffebe2],-5.6,0.4)
                stroke("M -1.45 -2.2 Q -1.6 -3.5 -0.45 -4.2",0xfff1e6,0.8)
                if down {stroke("M -2 2 Q 0 3 2 2",0xffbb5d,1)}
            }
        }
    }

    func hand(_ h:HandPose,active:Int?,pick:FingerChoice?,pressed:[Int:Int]=[:]) {
        let m=h.palm, s=h.sign
        var pressing=pressed
        if let pick,pick.right==h.right,let active {pressing[pick.finger]=active}
        for i in 0..<5 {
            let tip=h.tips[i]
            if pressing[i+1] != nil {
                glow(tip.x,tip.y+2,20,0xffdb77,0.86)
                dot(tip.x,tip.y+3,6,2.5,0xffea90)
            } else if tip.y>398 {
                fade(0.13){dot(tip.x+1,tip.y+5,4.8,2.7,ink)}
            }
        }
        // Narrow wrist, asymmetrical knuckle line and high thumb saddle.
        group(m.x,m.y,0,s*FingerRig.scale,FingerRig.scale) {
            wash("M -15 -32 C -13 -21 -22 -17 -25 -7 Q -28 1 -24 6 Q -20 9 -16 7 L -12 11 Q 3 14 20 9 Q 26 7 25 0 C 24 -11 14 -14 14 -32 Z",
                 [0xd58798,0xffc8c2,0xffe6de,0xffe5dc],-29,7,0x825268,1.45)
        }
        for i in [4,3,2,1,0] { digit(h,i,pressing[i+1] != nil) }
        group(m.x,m.y,0,s*FingerRig.scale,FingerRig.scale) {
            // Bridge the finger roots into a continuous back of the hand.
            wash("M -24 -6 Q -20 -15 -15 -21 L 14 -21 Q 17 -13 21 -10 L 24 0 Q 25 4 23 5 Q 19 4 15 6 Q 11 11 6 8 Q 0 12 -6 9 L -11 10 Q -17 10 -18 5 Q -21 2 -25 3 Z",
                 [0xffcfc9,0xffe8df,0xffe5dc],-20,7)
            fade(0.58) {
                stroke("M -18 5 Q -17 0 -13 -4",0xdf9da3,1)
                stroke("M 15 4 Q 15 -1 11 -5",0xf4bbbf,0.9)
                stroke("M -7 -12 Q -3 -15 3 -12",0xffffff,1.6)
            }
            // Fitted cuff with scalloped lace. Keep the wrist visible below it.
            group(0,-22,0.08) {
                wash("M -20 -17 Q 0 -21 20 -17 L 21 -2 Q 1 5 -21 -2 Z",
                     [0x766d97,0x494165,0x312b50],-19,1,0x2c2447,1.6)
                wash("M -21 -6 Q 0 0 21 -6 L 23 1 Q 24 6 18 5 Q 15 11 10 7 Q 5 13 0 9 Q -6 13 -10 7 Q -16 11 -18 5 Q -24 6 -23 0 Z",
                     [0xb2a4c6,0xf9f3ff,0xfffdf5],-4,10,0x786888,1.15)
                for j in -2...2 {
                    let x=Double(j)*8.4
                    group(x,-x*x*0.011,-x*0.018) {
                        blob("M -2 -2 L 0 6 L 2 -2 Z",0xd1c4db)
                        stroke("M -3 5 Q -1 7 1 6",ivory,1)
                    }
                }
                stroke("M -20 -9 Q 0 -3 20 -9",0xe8c491,1.4)
                dot(0,-7,4,4,0xebc88e,0x6b465b,0.9)
                dot(0,-7,2.6,2.6,0x646aa8)
                dot(-0.8,-8,0.95,0.95,0xf8feff)
            }
        }
    }

    func keyboard(active:Int?, status:String, detail:String, listening:Bool, busy:Bool, level:Double,time:Double,keysOn:Bool,voiceOn:Bool,singing:Double,output:Double=0,pulse:Double=0,show:FingerChoice?,scoreKeys:Set<Int>=[],cache:StageBitmap<KeyboardFace>?=nil,heartbeat:Double=0){
        let face = KeyboardFace(active: active, status: status, detail: detail, listening: listening,
                                busy: busy, keysOn: keysOn, voiceOn: voiceOn, singing: singing > 0.04,
                                accent: pulse > 0.30, show: show, scoreKeys: scoreKeys)
        if let cache {
            cache.draw(on: self, key: face, in: R(x: -296, y: 382, width: 592, height: 146)) {
                $0.keyboardFace(face)
            }
        } else {
            keyboardFace(face)
        }
        // Continuous animation never invalidates the key and label raster.
        group(0,Keys.top*(1-Keys.scale),0,Keys.scale,Keys.scale) {
            for s in [-1.0,1.0] {
                group(0,0,0,s,1) {
                    if pulse>0 { glow(304,448,28,0x7efff0,0.95*pulse) }
                    glint(304,448,7+8*pulse+3.5*heartbeat,pulse>0.2 ? ivory:gold)
                }
            }
            if output>0.0002 {
                let size=min(1,output*8)
                line(pt(-39,520),pt(-39+78*size,520),0xffdb85,2.5)
            }
            let color=listening ? 0x87ffdf : 0xcdefff
            if listening || busy {
                for i in 0..<5 {
                    let x = -289+4.0*Double(i),dy=1.2+abs(sin(time*7+Double(i)*2.4))*min(level*68,1)*7
                    line(pt(x,506-dy),pt(x,506+dy),color,2.4)
                }
            }
        }
    }

    private func keyboardFace(_ face: KeyboardFace) {
        let active = face.active, status = face.status, detail = face.detail
        let listening = face.listening, busy = face.busy, keysOn = face.keysOn, voiceOn = face.voiceOn
        let singing = face.singing, accent = face.accent, show = face.show, scoreKeys = face.scoreKeys
        group(0,Keys.top*(1-Keys.scale),0,Keys.scale,Keys.scale) {
            fade(0.15){dot(0,520,304,17,ink)}
            gradient(rect(-318,389,636,138,22),[0x527bba,0x263e7c,0x17244b],388,524,ink,4)
            paint(rect(-311,397,622,119,14),0x19284e,0x91dfff,1.7)
            gradient(rect(-296,399,592,94,6),[0x0d1436,0x263466],400,489)
            for m in Keys.whites {
                let x=Keys.layoutX(m)-9.6, a=m==active || scoreKeys.contains(m)
                let y=a ? 408.0:403.0
                let r=rect(x,y,19.2,489-y,2.6)
                gradient(r,a ? [0x43b6d7,0x7cffff,0x24b9e4] : [0xb5d8ed,0xfffef3,0xeaf6ff],y,488,0x334469,1.1)
                line(pt(x+2.3,y+3),pt(x+16.7,y+3),a ? 0xffffff:0xe3f5ff,2.8)
                if a {glow(x+10,442,30,ice,0.74)}
                if m==60 {dot(x+9.5,478,2.6,2.6,a ? 0x237aac:0xdaa049)}
            }
            for m in Keys.blacks {
                let x=Keys.layoutX(m),a=m==active || scoreKeys.contains(m)
                let y=a ? 446.0:441.0
                fade(0.32){paint(rect(x-6.5,y-2,15,489-y,3),ink)}
                gradient(rect(x-6.3,y,12.6,490-y,2.6),a ? [0x2098dd,0x85ffff,0x1786c1] : [0x26365e,0x0e1939,0x263967],y,489,0x121d41,1.2)
                paint(rect(x-4.9,y+1.3,9.8,5,1.6),a ? 0xdcffff:0x58668b)
                line(pt(x-4,y+9),pt(x-4,486),a ? ivory:0x39456c,1)
            }
            for s in [-1.0,1.0] {
                group(0,0,0,s,1) {
                    gradient(rect(296,397,16,97,6),[0x80b6e1,0x37558c,0x294678],398,485,ink,1.8)
                    line(pt(301,407),pt(301,479),0xaad9f1,1.6)
                }
            }
            func toggle(_ x:Double,_ title:String,_ enabled:Bool,_ color:Int){
                label(title,x-16,506,16,enabled ? 0xf6ffff:0xaeacc7)
                paint(rect(x+9,497,34,18,9),enabled ? color:0x696e90,0x141b3c,1)
                dot(x+(enabled ? 34:18),506,6.7,6.7,enabled ? ink:0xebecff)
            }
            toggle(-168,"琴声",keysOn,0x81fbe0)
            toggle(112,"哼唱",voiceOn,singing ? 0xffcf77:0x81fbe0)
            for (x,caption) in [(-86.0,"试听"),(210.0,"换装")] {
                paint(rect(x-25,494,50,24,9),0x2e4978,0x6c8bb4,1.1)
                label(caption,x,505.7,16,ivory)
            }
            if let m=active,let show {
                label(Keys.name(m)+"  ·  "+(show.right ? "右":"左")+" \(show.finger)",0,506,18,0xffedae,.bold)
            } else if !detail.isEmpty { label(detail,0,506,detail.count>6 ? 11:14,accent ? gold:0xe2fbff) }
            else {
                // Inlaid whale-tail emblem.
                blob("M 0 515 C 1 503 -7 499 -18 500 Q -14 510 -3 510 L 0 515 C 2 509 14 511 18 500 Q 4 498 0 508 Z",gold)
                dot(-22,502,1.5,1.5,ice);dot(21,500,2,2,ice)
            }
            let color=listening ? 0x87ffdf : 0xcdefff
            if !listening && !busy {blob("M -287 499 L -274 506 L -287 513 Z",color)}
            label(status,-247,506,16,color)
            for x in [260.0,269,278] {dot(x,506,2.7,2.7,0xcdeaff)}
        }
    }
}
