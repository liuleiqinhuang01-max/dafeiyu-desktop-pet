import AppKit
import ImageIO
import UniformTypeIdentifiers
@main enum QWalkPreview {
    static func main() throws {
        setbuf(stdout,nil)
        precondition(QWalkRig.assetsReady)
        let folder=URL(fileURLWithPath:CommandLine.arguments[1])
        let size=CGSize(width:276,height:150),view=CGSize(width:96,height:120)
        let count=192
        let gif=CGImageDestinationCreateWithURL(folder.appendingPathComponent("大肥鱼_双腿走跑.gif") as CFURL,UTType.gif.identifier as CFString,count,nil)!
        CGImageDestinationSetProperties(gif,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
        let opt=[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFDelayTime:0.055,kCGImagePropertyGIFUnclampedDelayTime:0.055]] as CFDictionary
        var last:[CGPoint?]=[nil,nil],maxLock:CGFloat=0,stancePairs=0,steps:[Int]=[0,0]
        var previousStance=[false,false],previousCycle=[-1,-1],unique=Set<UInt64>(),minInset=96,clipped=0
        for i in 0..<count {
            let right=i<96,t=Double(i%96)/95,travel:CGFloat=180*QWalkRig.travelProgress(t),dx:CGFloat=right ? 180:-180
            let origin=CGPoint(x:right ? travel:180-travel,y:15),p=QWalkRig.pose(distance:travel,progress:t,direction:CGPoint(x:dx,y:0),arrival:right ? .right:.left)
            if i==0 || i==96 {last=[nil,nil];previousStance=[false,false]}
            for (j,f) in [p.left.foot,p.right.foot].enumerated() {
                if f.stance && t<0.82 {
                    let world=CGPoint(x:origin.x+f.sole.x*QWalkRig.sourceScale,y:origin.y-f.sole.y*QWalkRig.sourceScale)
                    if let prior=last[j],previousStance[j],previousCycle[j]==f.cycle {let e=hypot(world.x-prior.x,world.y-prior.y);maxLock=max(maxLock,e);stancePairs+=1}
                    if !previousStance[j]{steps[j]+=1}
                    last[j]=world
                } else{last[j]=nil}
                previousStance[j]=f.stance;previousCycle[j]=f.cycle
            }
            let c=CGContext(data:nil,width:Int(size.width),height:Int(size.height),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(CGColor(srgbRed:0.09,green:0.14,blue:0.22,alpha:1));c.fill(CGRect(origin:.zero,size:size))
            QWalkRig.draw(in:c,bounds:CGRect(origin:origin,size:view),pose:p)
            CGImageDestinationAddImage(gif,c.makeImage()!,opt)
            if t<0.93 {
                let n=CGContext(data:nil,width:96,height:120,bitsPerComponent:8,bytesPerRow:384,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                n.clear(CGRect(origin:.zero,size:view));QWalkRig.draw(in:n,bounds:CGRect(origin:.zero,size:view),pose:p)
                let b=n.data!.assumingMemoryBound(to:UInt8.self)
                var inset=96,hash:UInt64=1469598103934665603
                for y in 0..<120 {for x in 0..<96 {
                    let k=y*384+x*4
                    if b[k+3]>20 {inset=min(inset,x,95-x,y,119-y)}
                    if y>70 {for q in 0..<4 {hash=(hash^UInt64(b[k+q]))&*1099511628211}}
                }}
                minInset=min(minInset,inset);if inset==0{clipped+=1};unique.insert(hash)
            }
        }
        precondition(CGImageDestinationFinalize(gif))
        print("native motion lower-body pixel hashes",unique.count,"boundary touches",clipped,"min inset",minInset,"stance pairs",stancePairs,"lock error",maxLock,"alternating steps",steps)
        precondition(unique.count>20 && clipped==0 && stancePairs>10 && maxLock<0.01 && steps.allSatisfy{$0>3})
        // Native actual shoe silhouette contact; verify representative stance
        // positions for both feet and both horizontal travel directions.
        var maxSoleError:CGFloat=0,maxBoneError:CGFloat=0,checked=0
        for direction in [CGPoint(x:1,y:0),CGPoint(x:-1,y:0),CGPoint(x:0,y:1),CGPoint(x:0,y:-1)] {
            for i in 0...12 {
                let pose=QWalkRig.pose(distance:CGFloat(i)*1.5,progress:0.45,direction:direction,arrival:.right)
                for (name,l) in [("left",pose.left),("right",pose.right)] {
                    maxBoneError=max(maxBoneError,abs(hypot(l.knee.x-l.hip.x,l.knee.y-l.hip.y)-82),abs(hypot(l.ankle.x-l.knee.x,l.ankle.y-l.knee.y)-84))
                    if l.foot.stance {
                        let y=QWalkRig.shoeRasterSole(name,l)!
                        maxSoleError=max(maxSoleError,abs(y-l.foot.sole.y)*QWalkRig.sourceScale);checked+=1
                    }
                }
            }
        }
        print("actual stance shoe raster samples",checked,"max native sole error",maxSoleError,"source bone length error",maxBoneError)
        precondition(checked>40 && maxSoleError<1 && maxBoneError<0.001)

    }
}
