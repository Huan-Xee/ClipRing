import AppKit
import XCTest
@testable import PasteBack

final class ImageRowTests: XCTestCase {
    private func png(red: Bool) throws -> Data {
        let width = red ? 720 : 480
        let height = red ? 480 : 720
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: red ? 1 : 0, green: 0, blue: red ? 0 : 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    private func descendants<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        root.subviews.compactMap { $0 as? T } + root.subviews.flatMap { descendants(type, in: $0) }
    }

    private func showsColor(_ imageView: NSImageView, red: Bool) -> Bool {
        guard !imageView.isHiddenOrHasHiddenAncestor, !imageView.visibleRect.isEmpty,
              let image = imageView.image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let color = NSBitmapImageRep(cgImage: image).colorAt(x: image.width / 2, y: image.height / 2)?
                .usingColorSpace(.sRGB) else { return false }
        return red ? color.redComponent - color.blueComponent > 0.7 : color.blueComponent - color.redComponent > 0.7
    }

    private func checkVisibleRows(windowTitle: String, filenames: [String], file: StaticString = #filePath,
                                  line: UInt = #line) throws {
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == windowTitle && $0.isVisible }, file: file, line: line)
        let root = try XCTUnwrap(window.contentView, file: file, line: line)
        let table = try XCTUnwrap(descendants(NSTableView.self, in: root).first, file: file, line: line)
        XCTAssertEqual(table.numberOfRows, filenames.count, file: file, line: line)
        for row in [0, filenames.count - 1, 0] {
            table.scrollRowToVisible(row)
            let deadline = Date().addingTimeInterval(3)
            var nameIsVisible = false
            var thumbnailIsCorrect = false
            repeat {
                root.layoutSubtreeIfNeeded()
                if NSLocationInRange(row, table.rows(in: table.visibleRect)),
                   let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) {
                    nameIsVisible = descendants(NSTextField.self, in: cell).contains {
                        !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty && $0.stringValue == filenames[row]
                    }
                    thumbnailIsCorrect = descendants(NSImageView.self, in: cell).contains {
                        showsColor($0, red: row.isMultiple(of: 2))
                    }
                }
                if nameIsVisible && thumbnailIsCorrect { break }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            } while Date() < deadline
            XCTAssertTrue(nameIsVisible, "\(windowTitle) row \(row) did not display \(filenames[row])", file: file, line: line)
            XCTAssertTrue(thumbnailIsCorrect, "\(windowTitle) row \(row) displayed the wrong image", file: file, line: line)
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: false), file: file, line: line)
            let preview = try XCTUnwrap(descendants(ClipboardThumbnailView.self, in: cell).first, file: file, line: line)
            XCTAssertGreaterThanOrEqual(preview.bounds.width, 160, file: file, line: line)
            XCTAssertGreaterThanOrEqual(preview.bounds.height, 104, file: file, line: line)
            XCTAssertGreaterThanOrEqual(table.rect(ofRow: row).height, preview.bounds.height, file: file, line: line)
            XCTAssertEqual(preview.imageScaling, .scaleProportionallyUpOrDown, file: file, line: line)
            let raster = try XCTUnwrap(preview.image?.cgImage(forProposedRect: nil, context: nil, hints: nil), file: file, line: line)
            XCTAssertGreaterThanOrEqual(max(raster.width, raster.height), 320, file: file, line: line)
            XCTAssertEqual(Double(raster.width) / Double(raster.height), row.isMultiple(of: 2) ? 1.5 : 2.0 / 3.0,
                           accuracy: 0.01, file: file, line: line)
        }
    }

    func testNamedThumbnailsRemainCorrectAfterScrollingBothLists() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("A macOS window session is required.") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try png(red: true)
        let blue = try png(red: false)
        let filenames = (0..<14).map { "样图-\($0).png" }
        let entries = try filenames.enumerated().map { offset, name in
            let bytes = offset.isMultiple(of: 2) ? red : blue
            let url = directory.appendingPathComponent(name)
            try bytes.write(to: url)
            let reference = ClipboardEntry.Representation(type: "public.file-url", data: Data(url.absoluteString.utf8))
            let formats = offset.isMultiple(of: 2) ? [.init(type: "public.png", data: bytes), reference] : [reference]
            return ClipboardEntry(items: [formats])
        }

        let history = HistoryPanel()
        defer { history.hide() }
        history.show(entries: entries, selected: 0)
        try checkVisibleRows(windowTitle: L("剪贴板历史"), filenames: filenames)
        history.hide()

        let search = SearchPanel(onQuery: { _ in }, onSubmit: { _ in }, onCancel: {})
        defer { search.hide() }
        search.show()
        search.update(results: entries.map { ClipboardSearchResult(entry: $0, detail: $0.subtitle) }, isIndexing: false)
        try checkVisibleRows(windowTitle: L("搜索剪贴板历史"), filenames: filenames)
    }
}
