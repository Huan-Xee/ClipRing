import AppKit

func makeMenuBarIcon() -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
        NSColor.black.set()

        // Only the exposed top and right edges of the back sheet are visible.
        let back = NSBezierPath()
        back.move(to: NSPoint(x: 5, y: 2))
        back.line(to: NSPoint(x: 14, y: 2))
        back.curve(to: NSPoint(x: 16.5, y: 4.5),
                   controlPoint1: NSPoint(x: 15.4, y: 2), controlPoint2: NSPoint(x: 16.5, y: 3.1))
        back.line(to: NSPoint(x: 16.5, y: 12))
        back.lineWidth = 1.5
        back.lineCapStyle = .round
        back.stroke()

        let front = NSBezierPath(roundedRect: NSRect(x: 1, y: 4.5, width: 12.75, height: 12.5),
                                 xRadius: 2.5, yRadius: 2.5)
        front.windingRule = .evenOdd
        for (y, width) in [(8.5, 7.0), (11.75, 4.5)] {
            front.appendRoundedRect(NSRect(x: 4, y: y, width: width, height: 1.5),
                                    xRadius: 0.75, yRadius: 0.75)
        }
        front.fill()
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "PasteBack"
    return image
}
