import AppKit

/// The cat head from the app icon as a menu bar template image. Drawn in code
/// because build-app.sh does not ship the SwiftPM resource bundle.
enum MenuBarIcon {
    /// The head's outline in the coordinates of AppIcon.icon/Assets/head.svg.
    private static let bounds = CGRect(x: 168, y: 216, width: 688, height: 596)

    @MainActor static let catHead: NSImage = {
        let height: CGFloat = 15
        let scale = height / bounds.height
        let size = NSSize(width: (bounds.width * scale).rounded(.up), height: height)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: (rect.width - bounds.width * scale) / 2, y: 0)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -bounds.minX, y: -bounds.minY)
            context.addPath(outline)
            // Larger than in the app icon, so they stay open at this size.
            context.addEllipse(in: CGRect(x: 322, y: 484, width: 112, height: 144))
            context.addEllipse(in: CGRect(x: 590, y: 484, width: 112, height: 144))
            context.setFillColor(.black)
            context.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        return image
    }()

    /// Keep in step with AppIcon.icon/Assets/head.svg.
    private static var outline: CGPath {
        let path = CGMutablePath()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        path.move(to: point(512, 296))
        path.addCurve(to: point(622, 310), control1: point(556, 296), control2: point(590, 301))
        path.addCurve(to: point(668, 296), control1: point(640, 315), control2: point(652, 308))
        path.addLine(to: point(742, 236))
        path.addCurve(to: point(825, 276), control1: point(778, 207), control2: point(824, 230))
        path.addLine(to: point(828, 440))
        path.addCurve(to: point(856, 578), control1: point(828, 478), control2: point(856, 520))
        path.addCurve(to: point(512, 812), control1: point(856, 732), control2: point(706, 812))
        path.addCurve(to: point(168, 578), control1: point(318, 812), control2: point(168, 732))
        path.addCurve(to: point(196, 440), control1: point(168, 520), control2: point(196, 478))
        path.addLine(to: point(199, 276))
        path.addCurve(to: point(282, 236), control1: point(200, 230), control2: point(246, 207))
        path.addLine(to: point(356, 296))
        path.addCurve(to: point(402, 310), control1: point(372, 308), control2: point(384, 315))
        path.addCurve(to: point(512, 296), control1: point(434, 301), control2: point(468, 296))
        path.closeSubpath()
        return path
    }
}
