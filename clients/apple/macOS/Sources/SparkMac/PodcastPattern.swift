import SwiftUI

struct PodcastPattern: View {
    let index: Int
    let ink: Color
    var lead = false

    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 150, y: size.height / 150)
            if lead { ctx.translateBy(x: 0, y: index == 7 ? -54 : -32) }
            Self.draw(&ctx, index, ink, lead ? 0.82 : 1.2)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private static func draw(_ ctx: inout GraphicsContext, _ i: Int, _ fg: Color, _ lineWidth: CGFloat) {
        if i >= 9 {
            illustrate(&ctx, i, fg, lineWidth)
            return
        }
        for j in 0..<[28,11,12,17,15,22,11,14,14][i] {
            let n=Double(j)
            var path=Path()
            switch i {
            case 0:
                let h=14+sin(n*0.28)*13+n*0.8
                path.addEllipse(in:CGRect(x:-25,y:-h,width:50,height:h*2))
                path=path.applying(CGAffineTransform(translationX:12+n*3,y:111).rotated(by:-0.524))
            case 1:
                let y=157-n*4.9
                path.addLines([CGPoint(x:-6,y:y),CGPoint(x:46,y:y-32),CGPoint(x:79,y:y-17),CGPoint(x:154,y:y-61)])
            case 2:
                let r=52-n*4
                path.addEllipse(in:CGRect(x:71+n*3-r,y:122-r,width:2*r,height:2*r))
            case 3:
                path.move(to:CGPoint(x:-5,y:145-n*3))
                path.addQuadCurve(to:CGPoint(x:87,y:106),control:CGPoint(x:45,y:42+n*4))
                path.addQuadCurve(to:CGPoint(x:160,y:64+n*4),control:CGPoint(x:129,y:170-n*4))
            case 4:
                path.addRect(CGRect(x:-42,y:-42,width:85,height:85))
                path=path.applying(CGAffineTransform(translationX:74,y:120).rotated(by:n*0.087))
            case 6:
                let y = 155 - n*5
                path.addLines([CGPoint(x:-3,y:y), CGPoint(x:37,y:y), CGPoint(x:68,y:y-26),
                               CGPoint(x:110,y:y-26), CGPoint(x:160,y:y-62)])
            case 7:
                path.addEllipse(in: CGRect(x:-62,y:-32,width:124,height:64))
                path = path.applying(CGAffineTransform(translationX:73,y:130).rotated(by:n * .pi / 18))
            case 8:
                let x = -65 + n*15
                path.addLines([CGPoint(x:x,y:165),CGPoint(x:x+62,y:71),CGPoint(x:x+120,y:165)])
            default:
                path.move(to:CGPoint(x:n*7,y:161))
                path.addQuadCurve(to:CGPoint(x:78,y:116),control:CGPoint(x:55,y:123))
                path.addQuadCurve(to:CGPoint(x:80+n*5,y:58),control:CGPoint(x:101,y:109))
            }
            ctx.stroke(path,with:.color(fg),lineWidth:lineWidth)
        }
    }

    private static func illustrate(_ ctx:inout GraphicsContext,_ index:Int,_ ink:Color,_ lineWidth:CGFloat) {
        let motif = index%5
        for j in 0..<[10,15,11,12,12][motif] {
            let n=Double(j)
            var p=Path()
            switch motif {
            case 0:
                let r=50-n*3
                p.addEllipse(in:CGRect(x:44+n*7-r,y:129-r,width:2*r,height:2*r))
            case 1:
                let x=n*12-20
                p.addLines([CGPoint(x:x,y:160),CGPoint(x:x+35,y:83),CGPoint(x:x+68,y:161)])
            case 2:
                p.addEllipse(in:CGRect(x:-69,y:-31,width:138,height:62))
                p=p.applying(CGAffineTransform(translationX:92,y:134).rotated(by:n*11*Double.pi/180))
            case 3:
                let y=149-n*4
                p.addLines([CGPoint(x:0,y:y),CGPoint(x:38,y:y),CGPoint(x:65,y:y-24),CGPoint(x:112,y:y-24),CGPoint(x:150,y:y-48)])
            default:
                let cy=Double(154-index%4*24)-n*3
                p.move(to:CGPoint(x:-8,y:88+n*6))
                p.addQuadCurve(to:CGPoint(x:80,y:106+n*4),control:CGPoint(x:58,y:cy))
                p.addQuadCurve(to:CGPoint(x:170,y:76+n*6),control:CGPoint(x:102,y:212+n*8-cy))
            }
            ctx.stroke(p,with:.color(ink),lineWidth:lineWidth)
        }
    }
}
