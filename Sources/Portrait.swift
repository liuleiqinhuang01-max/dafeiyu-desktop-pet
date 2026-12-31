import AppKit

private enum Portrait {
    static let anime=load("Whale"),mini=load("Chibi")
    static func load(_ name:String)->CGImage? {
        let u=Bundle.main.url(forResource:name,withExtension:"png") ?? URL(fileURLWithPath:"Assets/"+name+".png")
        guard let source=CGImageSourceCreateWithURL(u as CFURL,nil) else {return nil}
        return CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary)
    }
}
extension Pen {
    func singer(_ t:Double,_ gaze:Double,_ blink:Double,_ impact:Double,_ sing:Double,_ mouth:Double,_ chibi:Bool=false,breathing:Double?=nil){
        guard let sprite=chibi ? Portrait.mini : Portrait.anime else {return}
        let tilt = gaze*0.045+sin(t*1.4)*0.014+sing*0.032*sin(3.35*t)
        let y=10+(breathing ?? sin(t*2.24))*2.1+impact*2.4-sing*3
        let scale=chibi ? 0.352:0.448
        let x=gaze*10
        c.saveGState();c.clip(to:R(x:-353,y:0,width:706,height:405))
        group(x, y+scale*600,tilt,scale,scale) {
            group(-636,-600){
                group(0,1254,0,1,-1){
                    c.interpolationQuality = .medium
                    c.draw(sprite,in:R(x:0,y:0,width:1254,height:1254))
                }
                if chibi {
                    if blink>0.05 {
                        for side in [-1.0,1.0] {
                            group(633,0,0,side,1){
                                fade(smooth(min(1,blink*2))){
                                    wash("M 66 632 Q 86 570 135 566 L 205 560 L 218 579 L 277 644 L 238 667 L 210 692 L 170 709 L 83 697 L 67 669 Z",[0xf5d4ce,0xffe4df,0xffddd8],562,698)
                                    stroke("M 76 661 Q 155 698 239 633 L 260 630",0x45233d,12)
                                    stroke("M 209 652 L 232 655",0x51243e,6)
                                }
                            }
                        }
                    }
                    if mouth>0.045 {
                        group(634,739,0,1.98,0.66+1.47*mouth){
                            wash("M -22 -2 C -15 -9 14 -9 22 -2 Q 15 26 0 26 Q -14 26 -22 -2 Z",[0x77334d,0xce667a,0xff979d],-7,23,0x79374f,2.4)
                            blob("M -14 15 Q 0 5 14 15 Q 0 33 -14 15",0xffada8)
                            blob("M -17 -3 Q -3 -8 18 -3 Q 12 3 1 2 Q -14 1 -17 -3",ivory)
                        }
                    }
                    if sing>0.04 {glow(465,740,77,0xff8998,0.29*sing);glow(803,740,77,0xff8998,0.29*sing)}
                } else {
                if blink>0.01 {
                    let a=smooth(min(1,blink*1.9))
                    for s in [-1.0,1.0] {
                        group(637,0,0,s,1){
                            fade(a){
                                wash("M 40 440 Q 46 412 87 414 L 120 422 L 148 439 L 134 459 Q 115 470 101 473 L 51 474 Q 48 459 40 440 Z",[0xe6b8af,0xfcd4c7,0xffdfd6],413,473)
                                blob("M 46 453 Q 89 471 133 438 L 129 445 L 140 442 Q 100 474 52 460 Z",0x4b3044)
                                stroke("M 116 454 L 130 452 M 107 458 L 118 459",0x523549,2.7)
                            }
                        }
                    }
                }
                if mouth>0.045 {
                    let h=7+mouth*29
                    group(639,538,0,1+mouth*0.21,h/34){
                        wash("M -22 -2 C -16 -11 14 -11 22 -2 Q 15 26 0 26 Q -14 26 -22 -2 Z",[0x843b58,0xb8626a,0xed8b8d],-6,26,0x793c50,2.1)
                        blob("M -13 16 Q -1 5 13 16 Q 1 33 -13 16",0xffaaa0)
                        blob("M -17 -3 Q -3 -9 18 -3 Q 14 1 1 1 Q -14 0 -17 -3",0xfff8f1)
                    }
                }
                if sing>0 {
                    fade(sing*0.65) {
                        glow(548,496,37,0xff8c99,0.62);glow(730,496,37,0xff8c99,0.62)
                        glint(641,661,15,0xfff2b8,t*0.7)
                    }
                }
                }
            }
        }
        c.restoreGState()
        if sing>0.04 {
            for n in 0..<3 {
                let f=(t*0.55+Double(n)/3).truncatingRemainder(dividingBy:1)
                let s=n==1 ? -1.0:1.0
                fade(sing*sin(.pi*f)){
                    group(s*(178+40*f+sin(f*7)*12),229-164*f,0.23*s+0.1*sin(t),0.94,0.94) {
                        let col=n==0 ? 0xffcf77 : 0xa4eaff
                        glow(0,0,26,col,0.55)
                        blob("M -3 -11 L 12 -15 L 12 -8 L 1 -5 L 1 9 Q -1 17 -10 13 Q -15 8 -8 5 L -3 5 Z",col,0x494378,1.7)
                    }
                }
            }
        }
    }
}
