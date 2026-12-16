import SwiftUI

struct SparkMark: Shape {
    func path(in rect: CGRect) -> Path {
        // Quadratic curves from the Mac prototype's 24-point SVG.
        var mark = Path()
        mark.move(to: CGPoint(x: 11, y: 1))
        mark.addQuadCurve(to: CGPoint(x: 1, y: 12), control: CGPoint(x: 11, y: 11))
        mark.addQuadCurve(to: CGPoint(x: 11, y: 23), control: CGPoint(x: 11, y: 13))
        mark.addQuadCurve(to: CGPoint(x: 22, y: 12), control: CGPoint(x: 12, y: 13))
        mark.addQuadCurve(to: CGPoint(x: 11, y: 1), control: CGPoint(x: 12, y: 11))
        mark.closeSubpath()

        let center = CGPoint(x: 20, y: 5)
        mark.move(to: CGPoint(x: 20, y: 1))
        mark.addQuadCurve(to: CGPoint(x: 16, y: 5), control: center)
        mark.addQuadCurve(to: CGPoint(x: 20, y: 9), control: center)
        mark.addQuadCurve(to: CGPoint(x: 24, y: 5), control: center)
        mark.addQuadCurve(to: CGPoint(x: 20, y: 1), control: center)
        mark.closeSubpath()
        return mark.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
    }
}
