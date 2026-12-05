import AppKit
import ApplicationServices

/// Adds file URLs only when Finder is about to paste image pixels into a folder.
final class FinderImagePaste {
    typealias Format = ClipboardEntry.Representation
    private let board: NSPasteboard
    private let history: ClipboardHistory
    private let exportRoot: URL

    init(board: NSPasteboard = .general, history: ClipboardHistory, exportRoot: URL = ClipboardFileDrag.temporaryRoot) {
        self.board = board
        self.history = history
        self.exportRoot = exportRoot
    }

    /// Return promptly from the keyboard event tap. Capture and conversion happen after it returns.
    func handleIfNeeded(isCurrent: @escaping () -> Bool, isEditing: @escaping () -> Bool,
                        paste: @escaping () -> Void) -> Bool {
        if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny { return false }
        let change = board.changeCount
        let types = board.types ?? []
        guard types.contains(where: { ClipboardImage.isImageType($0.rawValue) }),
              !ClipboardHistory.isPrivate(types) else { return false }
        DispatchQueue.main.async { [self] in
            guard board.changeCount == change, isCurrent() else { return }
            guard !isEditing(), let originals = board.pasteboardItems, !originals.isEmpty,
                  originals.count <= 256, !originals.contains(where: { ClipboardHistory.isPrivate($0.types) }),
                  let input = imageItems(originals) else {
                if board.changeCount == change, isCurrent() { paste() }
                return
            }
            ClipboardFileDrag.queue.addOperation { [self] in
                let export = ClipboardImage.prepareFinderImages(input, root: exportRoot)
                DispatchQueue.main.async { [self] in
                    guard board.changeCount == change, isCurrent() else { return }
                    if let export, export.files.count == originals.count,
                       export.files.contains(where: \.generated), !isEditing() {
                        history.refresh()
                        guard board.changeCount == change, isCurrent() else { return }
                        if attach(files: export.files, to: originals, change: change) {
                            export.finish(copied: true, writers: [])
                        } else if board.changeCount != change {
                            return
                        }
                    }
                    guard isCurrent() else { return }
                    paste()
                }
            }
        }
        return true
    }

    private func imageItems(_ originals: [NSPasteboardItem]) -> [[Format]]? {
        var result: [[Format]] = []
        var remaining = 256 * 1024 * 1024
        for item in originals {
            var formats: [Format] = []
            for type in [NSPasteboard.PasteboardType.fileURL, .URL, ClipboardImage.urlNameType, .string] where item.types.contains(type) {
                if let data = item.data(forType: type), data.count <= 4096 {
                    formats.append(Format(type: type.rawValue, data: data))
                }
            }
            let types = item.types.filter { ClipboardImage.isImageType($0.rawValue) }
            for type in types.filter({ $0 != .tiff }) + types.filter({ $0 == .tiff }) {
                guard let data = item.data(forType: type), !data.isEmpty, data.count <= remaining else { continue }
                let bitmap = Format(type: type.rawValue, data: data)
                if ClipboardImage.bitmap([bitmap]) != nil {
                    remaining -= data.count
                    formats.append(bitmap)
                    break
                }
            }
            guard formats.contains(where: { ClipboardImage.isImageType($0.type) })
                    || ClipboardImage.fileReference(formats) != nil else { return nil }
            result.append(formats)
        }
        return result
    }

    private func attach(files: [ClipboardFileDrag.File], to items: [NSPasteboardItem], change: Int) -> Bool {
        if files.count == 1 {
            // addTypes appends to the first item without discarding the chat app's own flavors.
            guard board.addTypes([.fileURL], owner: nil) == change else { return false }
            return board.setData(files[0].url.dataRepresentation, forType: .fileURL)
        }
        // addTypes only addresses the first item. Preserve every original flavor when rebuilding a group.
        // If a promised representation cannot be read, keep the entire original clipboard intact.
        var group: [[Format]] = []
        var budget = 256 * 1024 * 1024
        for (item, file) in zip(items, files) {
            var formats = [Format(type: NSPasteboard.PasteboardType.fileURL.rawValue, data: file.url.dataRepresentation)]
            for type in item.types where type != .fileURL {
                guard let data = item.data(forType: type), data.count <= budget else { return false }
                budget -= data.count
                formats.append(Format(type: type.rawValue, data: data))
            }
            group.append(formats)
        }
        return board.changeCount == change && history.writePreparedItems(group)
    }

    static func isEditingText(in pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let element = focused as! AXUIElement
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success else { return false }
        return [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role as? String ?? "")
    }
}
