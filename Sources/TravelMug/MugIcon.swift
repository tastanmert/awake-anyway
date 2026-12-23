import AppKit

/// The menu bar mark: an empty cup, a full cup, or a full cup with its lid on.
enum MugIcon {
    enum Look: Hashable { case empty, full, lidded, paused }

    static func image(_ look: Look, description: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            draw(look)
            return true
        }
        image.isTemplate = true         // macOS colors it for the menu bar
        image.accessibilityDescription = description
        return image
    }

    private static func draw(_ look: Look) {
        NSColor.black.set()
        let isFilled = look == .full || look == .lidded
        let rim: CGFloat = 11.4

        let cup = NSBezierPath()
        cup.move(to: NSPoint(x: 4.3, y: rim))
        cup.line(to: NSPoint(x: 13.7, y: rim))
        cup.line(to: NSPoint(x: 12.4, y: 2.4))
        cup.curve(to: NSPoint(x: 11.3, y: 1.4), controlPoint1: NSPoint(x: 12.3, y: 1.8), controlPoint2: NSPoint(x: 11.9, y: 1.4))
        cup.line(to: NSPoint(x: 6.7, y: 1.4))
        cup.curve(to: NSPoint(x: 5.6, y: 2.4), controlPoint1: NSPoint(x: 6.1, y: 1.4), controlPoint2: NSPoint(x: 5.7, y: 1.8))
        cup.close()
        cup.lineWidth = 1.2
        cup.lineJoinStyle = .round
        cup.stroke()
        if isFilled { cup.fill() }

        // The sleeve is what makes it a coffee cup and not a bin.
        NSGraphicsContext.current?.compositingOperation = isFilled ? .destinationOut : .sourceOver
        for (y, inset) in [(8.6, 0.4), (4.9, 0.9)] as [(CGFloat, CGFloat)] {
            NSBezierPath(rect: NSRect(x: 4 + inset, y: y, width: 10 - 2 * inset, height: isFilled ? 0.9 : 1)).fill()
        }
        NSGraphicsContext.current?.compositingOperation = .sourceOver

        switch look {
        case .empty: break
        case .full: drawSteam()
        case .lidded, .paused: drawLid()
        }
    }

    private static func drawLid() {
        NSBezierPath(roundedRect: NSRect(x: 2.7, y: 12.9, width: 12.6, height: 2), xRadius: 1, yRadius: 1).fill()
        NSBezierPath(roundedRect: NSRect(x: 4.7, y: 14.4, width: 8.6, height: 2.4), xRadius: 0.9, yRadius: 0.9).fill()
    }

    private static func drawSteam() {
        for x in [7.1, 10.9] as [CGFloat] {
            let wisp = NSBezierPath()
            wisp.move(to: NSPoint(x: x, y: 13.2))
            wisp.curve(to: NSPoint(x: x, y: 17.4), controlPoint1: NSPoint(x: x + 1.6, y: 14.6), controlPoint2: NSPoint(x: x - 1.6, y: 16))
            wisp.lineWidth = 1.1
            wisp.lineCapStyle = .round
            wisp.stroke()
        }
    }
}
