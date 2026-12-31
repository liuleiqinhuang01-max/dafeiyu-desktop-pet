import AppKit
@main
struct Render {
    static func main() throws {
        _ = NSApplication.shared
        let args = CommandLine.arguments
        let scale=Double(args[2]) ?? 1, frames=Int(args[3]) ?? 1
        let stage=Stage()
        let icon=args[1].hasSuffix("icon")
        let w=Int((icon ? 512 : 720)*scale), h=Int((icon ? 512 : 540)*scale)
        for i in 0..<frames {
            try autoreleasepool {
                let t=Double(i)/30
                stage.chibi=frames>1 ? (160..<320).contains(i):args.contains("mini")
                if !icon {
                    if frames>1 {
                        if i%10==0 {
                            if let note=Exercise.midi(i){stage.play(note,t)}else{stage.reset(t)}
                        }
                    } else { stage.play(args.count>4 ? Int(args[4]):66,-0.14) }
                    stage.status="演示";stage.intensity=frames==1 ? 0.95:Exercise.sing(max(0,i-5))
                    if args.contains("--beat") {
                        stage.play(nil,-0.14)
                        stage.status="伴奏";stage.detail="120 BPM";stage.bpm=120;stage.lastBeat=t-0.035
                        stage.meter=0.018;stage.listening=true;stage.intensity=0
                    }
                    if args.contains("--hum") {
                        stage.play(nil,-0.14)
                        stage.status="试听";stage.detail="闭口嗯";stage.closedHum=true
                    }
                }
                let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:srgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.translateBy(x:Double(w)/2,y:Double(h))
                ctx.scaleBy(x:scale,y:-scale)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current=NSGraphicsContext(cgContext:ctx,flipped:true)
                let p=Pen(ctx)
                if icon {
                    let shape=p.rect(-222,34,444,444,101)
                    p.gradient(shape,[0x17295d,0x4295dd,0x65e3e7],40,459)
                    ctx.addPath(shape);ctx.clip()
                    p.group(0,53,0,1.078,1.078) {
                        p.group(0,-52,0,1.15,1.15){p.singer(0,0,0,0,0,0)}
                        p.group(0,-51) {p.keyboard(active:66,status:"",detail:"",listening:false,busy:false,level:0,time:0,keysOn:true,voiceOn:true,singing:0,show:nil)}
                    }
                } else {
                    if frames>1 {p.gradient(p.rect(-360,0,720,540,0),[0xf1fbff,0xc9e4fc],0,540)}
                    stage.draw(p,t)
                }
                NSGraphicsContext.restoreGraphicsState()
                let data=NSBitmapImageRep(cgImage:ctx.makeImage()!).representation(using:.png,properties:[:])!
                let n=frames>1 ? String(format:"%04d",i):""
                try data.write(to:URL(fileURLWithPath:args[1]+n+".png"))
            }
        }
    }
}
