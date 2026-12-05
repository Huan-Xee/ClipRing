import AppKit
import ImageIO
import XCTest
@testable import PasteBack

final class ImagePreviewPanelTests: XCTestCase {
    // White on the left and blue on the right makes EXIF rotation and
    // highlighted pixels independently observable.
    private func image(width: Int, height: Int, rotated: Bool = false) throws -> ClipboardEntry.Representation {
        let graphics = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        graphics.setFillColor(CGColor(gray: 1, alpha: 1))
        graphics.fill(CGRect(x: 0, y: 0, width: width, height: height))
        graphics.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        graphics.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
        let bitmap = try XCTUnwrap(graphics.makeImage())
        let type = rotated ? "public.jpeg" : "public.png"
        let bytes = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, type as CFString, 1, nil))
        let props = rotated ? [kCGImagePropertyOrientation: 6] as CFDictionary : nil
        CGImageDestinationAddImage(dest, bitmap, props)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return .init(type: type, data: bytes as Data)
    }

    private func pixel(in bitmap: CGImage, x: Int, yFromTop: Int) throws -> NSColor {
        let sample = try XCTUnwrap(bitmap.cropping(to: CGRect(x: x, y: yFromTop, width: 1, height: 1)))
        return try XCTUnwrap(NSBitmapImageRep(cgImage: sample).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
    }

    func testOrientationAndFileBackedPreview() throws {
        let jpeg = try image(width: 320, height: 160, rotated: true)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("旋转.jpg")
        try jpeg.data.write(to: file)
        let reference = ClipboardEntry.Representation(type: NSPasteboard.PasteboardType.fileURL.rawValue,
                                                     data: file.dataRepresentation)
        for formats in [[jpeg], [reference]] {
            let raster = try XCTUnwrap(ClipboardImage.preview(formats, maxPixelSize: 240))
            XCTAssertEqual(raster.width, 120)
            XCTAssertEqual(raster.height, 240)
            XCTAssertGreaterThan(try pixel(in: raster, x: 60, yFromTop: 60).redComponent, 0.90)
            XCTAssertLessThan(try pixel(in: raster, x: 60, yFromTop: 180).redComponent, 0.10)
        }
    }

    func testPlacementOnOffsetScreenAndNormalizedVisionCoordinates() throws {
        let screen = CGRect(x: -1450, y: 280, width: 1440, height: 880)
        let image = CGSize(width: 1200, height: 800)
        let leftList = CGRect(x: -1448, y: 560, width: 440, height: 420)
        let rightList = CGRect(x: -452, y: 560, width: 440, height: 420)
        for list in [leftList, rightList] {
            let frame = try XCTUnwrap(ImagePreviewPanel.frame(imageSize: image, beside: list, in: screen))
            XCTAssertTrue(screen.contains(frame))
            XCTAssertFalse(list.intersects(frame))
            if list == leftList { XCTAssertGreaterThan(frame.minX, list.maxX) }
            else { XCTAssertLessThan(frame.maxX, list.minX) }
            let area = ImagePreviewPanel.imageRect(size: image, in: frame)
            XCTAssertEqual(area.width / area.height, image.width / image.height, accuracy: 0.001)
        }
        let wideList = CGRect(x: screen.minX, y: screen.maxY - 400, width: screen.width, height: 400)
        let below = try XCTUnwrap(ImagePreviewPanel.frame(imageSize: image, beside: wideList, in: screen))
        XCTAssertTrue(screen.contains(below))
        XCTAssertLessThan(below.maxY, wideList.minY)
        XCTAssertNil(ImagePreviewPanel.frame(imageSize: image, beside: screen, in: screen))
        let icon = CGSize(width: 36, height: 24)
        let enlarged = try XCTUnwrap(ImagePreviewPanel.frame(imageSize: icon, beside: rightList, in: screen))
        let enlargedImage = ImagePreviewPanel.imageRect(size: icon, in: enlarged)
        XCTAssertGreaterThan(enlargedImage.width, 144)
        XCTAssertEqual(enlargedImage.width / enlargedImage.height, 1.5, accuracy: 0.001)
        XCTAssertTrue(screen.contains(enlarged))
        XCTAssertFalse(enlarged.intersects(rightList))

        let area = CGRect(x: 10, y: 20, width: 200, height: 100)
        let hit = try XCTUnwrap(ImagePreviewPanel.highlightRect(.init(x: 0.25, y: 0.75, width: 0.5, height: 0.125), in: area))
        XCTAssertEqual(hit, CGRect(x: 60, y: 95, width: 100, height: 12.5))
        XCTAssertEqual(ImagePreviewPanel.highlightRect(.init(x: -0.25, y: 0.5, width: 0.5, height: 1), in: area),
                       CGRect(x: 10, y: 70, width: 50, height: 50))
        XCTAssertNil(ImagePreviewPanel.highlightRect(.init(x: 1.5, y: 0, width: 1, height: 1), in: area))
    }

    func testDwellMultiImageSelectionHighlightAndCancellation() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("A macOS window session is required.") }
        let panel = ImagePreviewPanel()
        defer { panel.hide() }
        let entry = try ClipboardEntry(items: [[image(width: 160, height: 80)], [image(width: 160, height: 80, rotated: true)]])
        let anchor = CGRect(x: screen.visibleFrame.minX + 12, y: screen.visibleFrame.midY, width: 140, height: 160)
        let hit = CGRect(x: 0.15, y: 0.65, width: 0.7, height: 0.2)
        func visible() -> NSWindow? { NSApp.windows.first { $0.title == L("图片预览") && $0.isVisible } }
        func run(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        panel.select(entry: entry, beside: anchor, on: screen)
        run(0.18)
        panel.select(entry: entry, beside: anchor, on: screen, highlights: [hit], itemIndex: 1)
        run(0.17)
        XCTAssertNil(visible(), "The new item starts its own dwell interval.")
        let timeout = Date().addingTimeInterval(3)
        while visible() == nil, Date() < timeout { run(0.02) }
        let window = try XCTUnwrap(visible())
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.canBecomeMain)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertTrue(window.ignoresMouseEvents)
        XCTAssertTrue(screen.visibleFrame.contains(window.frame))
        let canvas = try XCTUnwrap(window.contentView)
        XCTAssertEqual(canvas.identifier?.rawValue, "clipboardImagePreviewCanvas")
        let rect = ImagePreviewPanel.imageRect(size: CGSize(width: 80, height: 160), in: canvas.bounds)
        XCTAssertEqual((canvas.bounds.height - 12) / (canvas.bounds.width - 12), 2, accuracy: 0.02)
        XCTAssertGreaterThan(rect.height, 160)

        func readCanvas() throws -> CGImage {
            let context = try XCTUnwrap(CGContext(data: nil, width: Int(canvas.bounds.width), height: Int(canvas.bounds.height),
                                                   bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            canvas.draw(canvas.bounds)
            NSGraphicsContext.restoreGraphicsState()
            return try XCTUnwrap(context.makeImage())
        }
        let marked = try readCanvas()
        let x = Int(rect.midX), yFromTop = Int(canvas.bounds.height - (rect.minY + rect.height * 0.75))
        let markedColor = try pixel(in: marked, x: x, yFromTop: yFromTop)
        panel.select(entry: entry, beside: anchor, on: screen, itemIndex: 1)
        XCTAssertTrue(visible() === window)
        let clearColor = try pixel(in: readCanvas(), x: x, yFromTop: yFromTop)
        XCTAssertGreaterThan(clearColor.blueComponent, 0.95)
        XCTAssertGreaterThan(clearColor.redComponent, 0.95)
        XCTAssertLessThan(markedColor.blueComponent, clearColor.blueComponent - 0.10)
        XCTAssertGreaterThan(markedColor.redComponent, 0.85)

        panel.select(entry: entry, beside: anchor, on: screen)
        XCTAssertNil(visible())
        panel.hide()
        run(0.4)
        XCTAssertNil(visible(), "Dismissing the list cancels the pending preview.")
    }
}
