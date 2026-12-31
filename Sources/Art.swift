import AppKit

typealias P = CGPoint
typealias R = CGRect
func pt(_ x: Double,_ y: Double)->P { P(x:x,y:y) }
func mix(_ a: Double,_ b: Double,_ f: Double)->Double { a + (b-a)*f }
func clamp(_ x: Double,_ lo: Double,_ hi: Double)->Double { min(hi,max(lo,x)) }
func smooth(_ x: Double)->Double { let u = clamp(x,0,1); return u*u*(3-2*u) }
func rgb(_ n:Int,_ a:Double=1)->CGColor {
    CGColor(srgbRed:Double((n>>16)&255)/255,green:Double((n>>8)&255)/255,blue:Double(n&255)/255,alpha:a)
}
let ink = 0x142655, ivory = 0xfffdf7, gold = 0xffd881, ice = 0x8af7ff
let srgb = CGColorSpace(name:CGColorSpace.sRGB)!
private var outlines = [String: CGPath]()

// One device-resolution image per layer, owned by the stage. Keep the fractional
// origin so text, key edges and fingertips land on the same pixels as vectors.
final class StageBitmap<Key: Equatable> {
    private var last: Key?
    private var transform = CGAffineTransform.identity
    private var image: CGImage?
    private var bounds = CGRect.zero

    func draw(on pen: Pen, key: Key, in region: CGRect, whenStill: Bool = false,
              paint: (Pen) -> Void) {
        let c = pen.c, axes = c.ctm
        // Layer-backed NSViews can have a positive y scale and omit Retina
        // scaling in ctm. Resolve the device axes before orienting our bitmap.
        let origin = c.convertToDeviceSpace(CGPoint.zero)
        let unit = c.convertToDeviceSpace(CGSize(width: 1, height: 1))
        guard axes.b == 0, axes.c == 0, unit.width > 0, unit.height != 0 else {
            paint(pen)
            return
        }
        let matrix = CGAffineTransform(a: unit.width, b: 0, c: 0, d: -abs(unit.height),
                                       tx: origin.x, ty: unit.height > 0 ? -origin.y : origin.y)
        if last != key || transform != matrix {
            last = key
            transform = matrix
            image = nil
            // A moving hand usually won't reuse this pose even once.
            if whenStill { paint(pen); return }
        }
        if image == nil {
            let pixels = region.applying(matrix).integral
            guard pixels.width > 0, pixels.height > 0, pixels.width * pixels.height <= 2_000_000,
                  let layer = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height),
                                        bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                                    CGBitmapInfo.byteOrder32Little.rawValue) else {
                paint(pen)
                return
            }
            bounds = pixels.applying(matrix.inverted())
            layer.translateBy(x: -pixels.minX, y: -pixels.minY)
            layer.concatenate(matrix)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: layer, flipped: true)
            paint(Pen(layer))
            NSGraphicsContext.restoreGraphicsState()
            image = layer.makeImage()
        }
        guard let image else { paint(pen); return }
        pen.group(bounds.minX, bounds.maxY, 0, 1, -1) {
            c.interpolationQuality = .none
            c.draw(image, in: CGRect(origin: .zero, size: bounds.size))
        }
    }
}
// Fixed control points in a 720 × 540 space, with the origin above middle C.
private func outline(_ d:String)->CGPath {
    if let p=outlines[d] {return p}
    var it=d.split(separator:" ").makeIterator()
    func coord()->P {pt(Double(it.next()!)!,Double(it.next()!)!)}
    let p=CGMutablePath()
    while let t=it.next() {
        switch t {
        case "M":p.move(to:coord())
        case "L":p.addLine(to:coord())
        case "C":let a=coord(),b=coord();p.addCurve(to:coord(),control1:a,control2:b)
        case "Q":let a=coord();p.addQuadCurve(to:coord(),control:a)
        case "Z":p.closeSubpath()
        default:preconditionFailure("Unknown path segment \(t)")
        }
    }
    outlines[d]=p
    return p
}
struct Pen {
    let c:CGContext
    init(_ context:CGContext){c=context;c.setLineCap(.round);c.setLineJoin(.round)}
    func group(_ x:Double=0,_ y:Double=0,_ angle:Double=0,_ sx:Double=1,_ sy:Double=1,_ f:()->Void) {
        c.saveGState();c.translateBy(x:x,y:y);c.rotate(by:angle);c.scaleBy(x:sx,y:sy);f();c.restoreGState()
    }
    func fade(_ a:Double,_ f:()->Void){c.saveGState();c.setAlpha(a);f();c.restoreGState()}
    func paint(_ p:CGPath,_ col:Int?,_ border:Int?=nil,_ w:Double=2){
        if let col {c.addPath(p);c.setFillColor(rgb(col));c.fillPath()}
        if let border {c.addPath(p);c.setStrokeColor(rgb(border));c.setLineWidth(w);c.strokePath()}
    }
    func gradient(_ p:CGPath,_ colors:[Int],_ y:Double,_ end:Double,_ border:Int?=nil,_ w:Double=2) {
        c.saveGState();c.addPath(p);c.clip()
        let g=CGGradient(colorsSpace:srgb,colors:colors.map {rgb($0)} as CFArray,locations:nil)!
        c.drawLinearGradient(g,start:pt(0,y),end:pt(0,end),options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        c.restoreGState();if let border {paint(p,nil,border,w)}
    }
    func wash(_ s:String,_ colors:[Int],_ y:Double,_ end:Double,_ border:Int?=nil,_ w:Double=2) {
        gradient(outline(s),colors,y,end,border,w)
    }
    func blob(_ s:String,_ color:Int,_ edge:Int?=nil,_ w:Double=2){paint(outline(s),color,edge,w)}
    func stroke(_ s:String,_ color:Int,_ w:Double=2){paint(outline(s),nil,color,w)}
    func dot(_ x:Double,_ y:Double,_ rx:Double,_ ry:Double,_ fill:Int?,_ edge:Int?=nil,_ w:Double=2){
        paint(oval(x,y,rx,ry),fill,edge,w)
    }
    func oval(_ x:Double,_ y:Double,_ rx:Double,_ ry:Double)->CGPath {
        CGPath(ellipseIn:R(x:x-rx,y:y-ry,width:2*rx,height:2*ry),transform:nil)
    }
    func rect(_ x:Double,_ y:Double,_ w:Double,_ h:Double,_ r:Double)->CGPath{
        CGPath(roundedRect:R(x:x,y:y,width:w,height:h),cornerWidth:r,cornerHeight:r,transform:nil)
    }
    func line(_ a:P,_ b:P,_ col:Int,_ width:Double) {
        c.setStrokeColor(rgb(col));c.setLineWidth(width);c.beginPath();c.move(to:a);c.addLine(to:b);c.strokePath()
    }
    func glint(_ x:Double,_ y:Double,_ size:Double,_ color:Int=ivory,_ a:Double=0) {
        group(x,y,a,size/10,size/10) {
            blob("M 0 -12 Q 1 -2 9 0 Q 1 2 0 12 Q -1 2 -9 0 Q -1 -2 0 -12 Z",color)
        }
    }
    func glow(_ x:Double,_ y:Double,_ r:Double,_ color:Int,_ strength:Double) {
        let g=CGGradient(colorsSpace:srgb,colors:[rgb(color,strength),rgb(color,0)] as CFArray,locations:nil)!
        c.drawRadialGradient(g,startCenter:pt(x,y),startRadius:0,endCenter:pt(x,y),endRadius:r,options:[])
    }
    func label(_ s:String,_ x:Double,_ y:Double,_ size:Double,_ col:Int,_ weight:NSFont.Weight = .semibold) {
        let a:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:size,weight:weight),.foregroundColor:NSColor(cgColor:rgb(col))!]
        let t=s as NSString, sz=t.size(withAttributes:a)
        t.draw(at:pt(x-sz.width/2,y-sz.height/2),withAttributes:a)
    }
}
