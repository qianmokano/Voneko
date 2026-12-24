import AppKit

/// The cat from the app icon as a menu bar template image. Drawn in code
/// because build-app.sh does not ship the SwiftPM resource bundle.
enum MenuBarIcon {
    /// What the drawing covers in the coordinates of AppIcon.icon/Assets.
    private static let bounds = CGRect(x: 160, y: 208, width: 704, height: 596)

    @MainActor static let cat: NSImage = {
        let height: CGFloat = 15
        let scale = height / bounds.height
        let size = NSSize(width: (bounds.width * scale).rounded(.up), height: height)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: (rect.width - bounds.width * scale) / 2, y: 0)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -bounds.minX, y: -bounds.minY)
            context.setFillColor(.black)
            context.setStrokeColor(.black)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineWidth(72)
            context.addPath(lines)
            context.strokePath()
            context.fillEllipse(in: CGRect(x: 448, y: 642, width: 128, height: 128))
            return true
        }
        image.isTemplate = true
        return image
    }()

    /// The centre lines of cat.svg and signal.svg; keep them in step.
    private static var lines: CGPath {
        let path = CGMutablePath()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        /// An arc over the top, centred on x = 512, with its ends at `y`.
        func addArch(halfWidth: CGFloat, y: CGFloat, radius: CGFloat) {
            let angle = asin(halfWidth / radius)
            path.addArc(
                center: point(512, y + (radius * radius - halfWidth * halfWidth).squareRoot()), radius: radius,
                startAngle: -.pi / 2 - angle, endAngle: -.pi / 2 + angle, clockwise: false
            )
        }
        path.move(to: point(286, 764))
        path.addQuadCurve(to: point(200, 500), control: point(196, 660))
        path.addQuadCurve(to: point(232, 262), control: point(202, 380))
        path.addQuadCurve(to: point(260, 252), control: point(238, 238))
        path.addLine(to: point(396, 350))
        addArch(halfWidth: 116, y: 350, radius: 440)
        path.addLine(to: point(764, 252))
        path.addQuadCurve(to: point(792, 262), control: point(786, 238))
        path.addQuadCurve(to: point(824, 500), control: point(822, 380))
        path.addQuadCurve(to: point(738, 764), control: point(828, 660))

        path.move(to: point(352, 562))
        addArch(halfWidth: 160, y: 562, radius: 226)
        return path
    }
}
