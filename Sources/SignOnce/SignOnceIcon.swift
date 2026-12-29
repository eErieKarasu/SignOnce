import SwiftUI

// Optical sizing for the menu bar. The nib slit and the gap at the cap are
// wider than in the large Icon Composer artwork so they survive at 1×.
enum SignOnceIcon {
    static let side: CGFloat = 18

    static let loop = arrow(start: .degrees(9))
    private static let alertLoop = arrow(start: .degrees(-46))

    private static func arrow(start: Angle) -> Path {
        var arc = Path()
        arc.addArc(center: CGPoint(x: 8.8, y: 9.3), radius: 7,
                   startAngle: start, endAngle: .degrees(247), clockwise: false)
        var arrow = Path()
        arrow.move(to: CGPoint(x: 4.45, y: 1.6))
        arrow.addQuadCurve(to: CGPoint(x: 5.1, y: 0.8), control: CGPoint(x: 4, y: 0.72))
        arrow.addLine(to: CGPoint(x: 8.4, y: 1.02))
        arrow.addQuadCurve(to: CGPoint(x: 8.8, y: 1.98), control: CGPoint(x: 9.55, y: 1.1))
        arrow.addLine(to: CGPoint(x: 6.68, y: 4.5))
        arrow.addQuadCurve(to: CGPoint(x: 5.72, y: 4.35), control: CGPoint(x: 6.1, y: 5.25))
        arrow.closeSubpath()
        return arrow.union(arc.strokedPath(StrokeStyle(lineWidth: 1.75, lineCap: .round)))
    }

    static let nib: Path = {
        var pen = Path()
        pen.addArc(center: CGPoint(x: 4, y: 0), radius: 1.24,
                   startAngle: .degrees(-156), endAngle: .degrees(156), clockwise: false)
        pen.addLine(to: CGPoint(x: 0.5, y: 0.5))
        pen.addQuadCurve(to: CGPoint(x: 0.3, y: 1.1), control: CGPoint(x: -0.2, y: 0.5))
        pen.addLine(to: CGPoint(x: 4.8, y: 3.55))
        pen.addQuadCurve(to: CGPoint(x: 5.9, y: 3.65), control: CGPoint(x: 5.3, y: 3.85))
        pen.addLine(to: CGPoint(x: 8.2, y: 2.8))
        pen.addLine(to: CGPoint(x: 8.2, y: -2.8))
        pen.addLine(to: CGPoint(x: 5.9, y: -3.65))
        pen.addQuadCurve(to: CGPoint(x: 4.8, y: -3.55), control: CGPoint(x: 5.3, y: -3.85))
        pen.addLine(to: CGPoint(x: 0.3, y: -1.1))
        pen.addQuadCurve(to: CGPoint(x: 0.5, y: -0.5), control: CGPoint(x: -0.2, y: -0.5))
        pen.closeSubpath()
        pen.addRoundedRect(in: CGRect(x: 9.4, y: -3.1, width: 2.9, height: 6.2),
                           cornerSize: CGSize(width: 0.9, height: 0.9))
        return pen.applying(CGAffineTransform(translationX: 5.6, y: 12.65).rotated(by: -.pi / 4))
    }()

    private static let exclamation: Path = {
        var path = Path(roundedRect: CGRect(x: 8, y: 4.8, width: 2, height: 5.7), cornerRadius: 1)
        path.addEllipse(in: CGRect(x: 7.9, y: 11.6, width: 2.2, height: 2.2))
        return path
    }()

    static func menuImage(attention: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            context.addPath((attention ? alertLoop : loop).cgPath)
            context.fillPath()
            context.addPath((attention ? exclamation : nib).cgPath)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = attention ? "SignOnce 需要处理" : "SignOnce"
        return image
    }
}

struct SignOnceMark: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let tile = dark ? [Color(red: 0.08, green: 0.15, blue: 0.31), Color(red: 0.02, green: 0.04, blue: 0.11)]
                        : [Color(red: 0.04, green: 0.52, blue: 1), Color(red: 0.08, green: 0.1, blue: 0.57)]
        Canvas { context, size in
            let scale = size.width / (SignOnceIcon.side + 4)
            context.translateBy(x: 2 * scale, y: 2 * scale)
            context.scaleBy(x: scale, y: scale)
            let bottom = CGPoint(x: 9, y: SignOnceIcon.side)
            context.fill(SignOnceIcon.loop, with: .linearGradient(
                Gradient(colors: [Color(red: 0.62, green: 1, blue: 0.88), .cyan]),
                startPoint: .zero, endPoint: bottom))
            context.fill(SignOnceIcon.nib, with: .linearGradient(
                Gradient(colors: [.white, dark ? Color(red: 0.27, green: 0.54, blue: 1) : .white]),
                startPoint: .zero, endPoint: bottom))
        }
        .background(LinearGradient(colors: tile, startPoint: .top, endPoint: .bottom), in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.2), lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}
