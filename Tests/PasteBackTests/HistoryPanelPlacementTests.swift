import AppKit
import XCTest
@testable import PasteBack

final class HistoryPanelPlacementTests: XCTestCase {
    private let desktop = NSRect(x: 40, y: 60, width: 1500, height: 1050)

    func testScreenSelectionForJoinedDisplaysAndSharedEdge() {
        let left = NSRect(x: -1600, y: -100, width: 1600, height: 900)
        let main = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let upper = NSRect(x: 500, y: 1100, width: 1200, height: 800)
        let displays = [upper, left, main]
        for (pointer, expected) in [(NSPoint(x: -700, y: -50), 1), (NSPoint(x: 900, y: 1420), 0),
                                    (NSPoint(x: -0.25, y: 300), 1), (NSPoint(x: 0, y: 300), 2),
                                    (NSPoint(x: 0.25, y: 300), 2)] {
            XCTAssertEqual(HistoryPanel.screenIndex(near: pointer, in: displays), expected)
        }
    }

    func testScreenSelectionFallsBackToNearestDisplayInGapsAndBeyondOuterEdges() {
        let main = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let upper = NSRect(x: 500, y: 1100, width: 1200, height: 800)
        let displays = [main, upper]
        for (pointer, expected) in [(NSPoint(x: 800, y: 1070), 1), (NSPoint(x: 800, y: 930), 0),
                                    (NSPoint(x: 1440, y: 240), 0), (NSPoint(x: 1700, y: 1900), 1),
                                    (NSPoint(x: 2200, y: 2200), 1), (NSPoint(x: -300, y: -100), 0)] {
            XCTAssertEqual(HistoryPanel.screenIndex(near: pointer, in: displays), expected)
        }
        XCTAssertNil(HistoryPanel.screenIndex(near: .zero, in: []))
    }

    private func checkFits(_ panel: NSRect, in visible: NSRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThan(panel.width, 0, file: file, line: line)
        XCTAssertGreaterThan(panel.height, 0, file: file, line: line)
        XCTAssertGreaterThanOrEqual(panel.minX, visible.minX, file: file, line: line)
        XCTAssertGreaterThanOrEqual(panel.minY, visible.minY, file: file, line: line)
        XCTAssertLessThanOrEqual(panel.maxX, visible.maxX, file: file, line: line)
        XCTAssertLessThanOrEqual(panel.maxY, visible.maxY, file: file, line: line)
    }

    func testCenterOpensBelowAndRightWithEightPointGap() {
        let point = NSPoint(x: desktop.midX, y: desktop.midY)
        let frame = HistoryPanel.frame(near: point, in: desktop, rowHeights: Array(repeating: 52, count: 4))
        checkFits(frame, in: desktop)
        XCTAssertEqual(frame.minX, point.x + 8, accuracy: 0.5)
        XCTAssertEqual(frame.maxY, point.y - 8, accuracy: 0.5)
    }

    func testFourCornersFlipTheRequiredAxesIndependently() {
        for right in [false, true] {
            for top in [false, true] {
                let point = NSPoint(x: right ? desktop.maxX - 1 : desktop.minX + 1,
                                    y: top ? desktop.maxY - 1 : desktop.minY + 1)
                let frame = HistoryPanel.frame(near: point, in: desktop, rowHeights: Array(repeating: 52, count: 40))
                checkFits(frame, in: desktop)
                XCTAssertEqual(right ? frame.maxX : frame.minX, point.x + (right ? -8 : 8), accuracy: 0.5)
                XCTAssertEqual(top ? frame.maxY : frame.minY, point.y + (top ? -8 : 8), accuracy: 0.5)
            }
        }
    }

    func testSecondaryDisplayUsesItsOwnNegativeGlobalCoordinates() {
        let display = NSRect(x: -1920, y: -320, width: 1920, height: 1024)
        let point = NSPoint(x: -652, y: 256)
        let frame = HistoryPanel.frame(near: point, in: display, rowHeights: Array(repeating: 52, count: 3))
        checkFits(frame, in: display)
        XCTAssertEqual(frame.minX, point.x + 8, accuracy: 0.5)
        XCTAssertEqual(frame.maxY, point.y - 8, accuracy: 0.5)
    }

    func testPointerInMenuBarOrDockStillPlacesWindowInsideVisibleDesktop() {
        // A left Dock and a top menu bar reduce this screen's usable rectangle.
        let visible = NSRect(x: 88, y: 0, width: 1352, height: 872)
        for point in [NSPoint(x: 10, y: 430), NSPoint(x: 1390, y: 889)] {
            checkFits(HistoryPanel.frame(near: point, in: visible, rowHeights: Array(repeating: 52, count: 40)), in: visible)
        }
        let bottomDock = NSRect(x: 0, y: 80, width: 1440, height: 792)
        checkFits(HistoryPanel.frame(near: NSPoint(x: 700, y: 10), in: bottomDock, rowHeights: Array(repeating: 52, count: 2)), in: bottomDock)
        let rightDock = NSRect(x: 0, y: 0, width: 1352, height: 872)
        checkFits(HistoryPanel.frame(near: NSPoint(x: 1420, y: 410), in: rightDock, rowHeights: Array(repeating: 52, count: 2)), in: rightDock)
    }

    func testShortScreenAndEmptyHistoryHaveBoundedFrames() {
        for available in [NSRect(x: -900, y: 45, width: 800, height: 270),
                          NSRect(x: 120, y: -20, width: 280, height: 120)] {
            for count in [0, 40] {
                let frame = HistoryPanel.frame(near: NSPoint(x: available.midX, y: available.midY),
                                               in: available, rowHeights: Array(repeating: 52, count: count))
                checkFits(frame, in: available)
            }
        }
        let point = NSPoint(x: desktop.midX, y: desktop.midY)
        let empty = HistoryPanel.frame(near: point, in: desktop, rowHeights: [])
        XCTAssertEqual(empty.minX, point.x + 8, accuracy: 0.5)
        XCTAssertEqual(empty.maxY, point.y - 8, accuracy: 0.5)
    }

    func testMixedRowHeightsAndScrollableCap() {
        let pointer = NSPoint(x: desktop.minX, y: desktop.maxY)
        let mixed = HistoryPanel.frame(near: pointer, in: desktop, rowHeights: [122, 52, 122])
        XCTAssertEqual(mixed.height, 106 + 122 + 52 + 122)
        let eight = HistoryPanel.frame(near: pointer, in: desktop, rowHeights: Array(repeating: 52, count: 7) + [122])
        XCTAssertEqual(eight.height, 106 + 7 * 52)
        let photos = Array<CGFloat>(repeating: 122, count: 40)
        let many = HistoryPanel.frame(near: pointer, in: desktop, rowHeights: photos)
        XCTAssertEqual(many.height, 600)
        let laptop = NSRect(x: -900, y: 40, width: 800, height: 650)
        let short = HistoryPanel.frame(near: pointer, in: laptop, rowHeights: photos)
        XCTAssertEqual(short.height, laptop.height * 0.75)
        checkFits(short, in: laptop)
    }

    func testReopeningMixedHistoryUpdatesCachedRowHeights() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("An active display is required.") }
        let panel = HistoryPanel()
        defer { panel.hide() }
        let photo = ClipboardEntry(items: [[.init(type: "public.file-url",
            data: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png").dataRepresentation)]])
        let text = ClipboardEntry(items: [[.init(type: "public.utf8-plain-text", data: Data("sample".utf8))]])
        for entries in [[photo, text], [text, photo], [text]] {
            panel.show(entries: entries, selected: entries.count - 1)
            let window = try XCTUnwrap(NSApp.windows.first { $0.title == L("剪贴板历史") && $0.isVisible })
            let surface = try XCTUnwrap(window.contentView)
            surface.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSScrollView }.first)
            let table = try XCTUnwrap(scroll.documentView as? NSTableView)
            XCTAssertEqual(table.numberOfRows, entries.count)
            XCTAssertEqual(table.selectedRow, entries.count - 1)
            for (row, entry) in entries.enumerated() {
                XCTAssertEqual(table.rect(ofRow: row).height, entry.symbolName == "photo" ? 122 : 52)
            }
        }
    }

    func testShownWindowUsesTheScreenContainingTheActualPointer() throws {
        _ = NSApplication.shared
        let point = NSEvent.mouseLocation
        guard let display = NSScreen.screens.first(where: { $0.frame.contains(point) }) else {
            throw XCTSkip("An active display containing the pointer is required.")
        }
        let panel = HistoryPanel()
        defer { panel.hide() }
        panel.show(entries: [], selected: 0)
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == L("剪贴板历史") && $0.isVisible })
        guard NSEvent.mouseLocation == point else { throw XCTSkip("The pointer moved while the panel was being shown.") }
        let expected = HistoryPanel.frame(near: point, in: display.visibleFrame, rowHeights: [])
        XCTAssertEqual(window.frame.minX, expected.minX, accuracy: 1)
        XCTAssertEqual(window.frame.minY, expected.minY, accuracy: 1)
        XCTAssertEqual(window.frame.width, expected.width, accuracy: 1)
        XCTAssertEqual(window.frame.height, expected.height, accuracy: 1)
    }
}
