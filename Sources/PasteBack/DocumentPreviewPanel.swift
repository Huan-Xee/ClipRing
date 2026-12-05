import AppKit
import PDFKit
import Quartz

private final class DocumentPreviewWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class DocumentPreviewSurface: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

final class DocumentPreviewPanel: NSObject, PDFViewDelegate {
    private let window = DocumentPreviewWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 450),
                                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let title = NSTextField(labelWithString: "")
    private let position = NSTextField(labelWithString: "")
    private let previous = NSButton()
    private let next = NSButton()
    private let viewport = NSView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var displayed: NSView?
    private var selectionID: UUID?
    private var items: [ClipboardDocumentPreview.Item] = []
    private var index = 0
    private var work: BlockOperation?
    private let reader: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "PasteBack.document-preview"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    var visibleFrame: NSRect? { window.isVisible ? window.frame : nil }

    override init() {
        super.init()
        window.title = L("文件预览")
        window.identifier = .init("clipboardDocumentPreview")
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.animationBehavior = .none

        let surface = DocumentPreviewSurface(frame: window.contentRect(forFrameRect: window.frame))
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 10
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        title.identifier = .init("documentPreviewTitle")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        position.identifier = .init("documentPreviewPosition")
        position.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        position.textColor = .secondaryLabelColor
        configure(previous, "chevron.left", label: L("上一个文件"), identifier: "documentPreviewPrevious", action: #selector(previousItem))
        configure(next, "chevron.right", label: L("下一个文件"), identifier: "documentPreviewNext", action: #selector(nextItem))
        let header = NSStackView(views: [title, position, previous, next])
        header.orientation = .horizontal
        header.distribution = .fill
        header.alignment = .centerY
        header.spacing = 6
        let separator = NSBox()
        separator.boxType = .separator
        for child in [header, separator, viewport] {
            child.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(child)
        }
        status.alignment = .center
        status.identifier = .init("documentPreviewStatus")
        status.textColor = .secondaryLabelColor
        status.translatesAutoresizingMaskIntoConstraints = false
        viewport.addSubview(status)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -10),
            header.topAnchor.constraint(equalTo: surface.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 38),
            separator.topAnchor.constraint(equalTo: header.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            viewport.topAnchor.constraint(equalTo: separator.bottomAnchor),
            viewport.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            viewport.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            viewport.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            status.centerXAnchor.constraint(equalTo: viewport.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: viewport.centerYAnchor),
            status.widthAnchor.constraint(lessThanOrEqualTo: viewport.widthAnchor, constant: -20)
        ])
        window.contentView = surface
    }

    private func configure(_ button: NSButton, _ symbol: String, label: String, identifier: String, action: Selector) {
        button.identifier = .init(identifier)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.title = ""
        button.imagePosition = .imageOnly
        button.bezelStyle = .texturedRounded
        button.controlSize = .small
        button.refusesFirstResponder = true
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.target = self
        button.action = action
    }

    func show(items: [ClipboardDocumentPreview.Item], selectionID: UUID, beside anchor: NSRect, on screen: NSScreen?) {
        guard !items.isEmpty, let target = screen ?? NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main,
              let frame = Self.frame(beside: anchor, in: target.visibleFrame) else {
            hide()
            return
        }
        if window.frame != frame { window.setFrame(frame, display: window.isVisible) }
        if self.selectionID == selectionID, self.items == items { return }
        let sameRecord = self.selectionID == selectionID
        let current = sameRecord && self.items.indices.contains(index) ? self.items[index] : nil
        self.selectionID = selectionID
        self.items = items
        if let current, let retained = items.firstIndex(of: current) {
            index = retained
            updateHeader()
            return
        }
        index = current.flatMap { old in items.firstIndex(where: { $0.source == old.source }) }
            ?? (sameRecord ? min(index, items.count - 1) : 0)
        loadCurrent()
    }

    @objc private func previousItem() {
        guard index > 0 else { return }
        index -= 1
        loadCurrent()
    }

    @objc private func nextItem() {
        guard index + 1 < items.count else { return }
        index += 1
        loadCurrent()
    }

    private func updateHeader() {
        let item = items[index]
        title.stringValue = item.title
        title.toolTip = item.title
        position.stringValue = "\(index + 1) / \(items.count)"
        position.setAccessibilityLabel(L("第 %ld 个文件，共 %ld 个", index + 1, items.count))
        for control in [position, previous, next] { control.isHidden = items.count == 1 }
        previous.isEnabled = index > 0
        next.isEnabled = index + 1 < items.count
    }

    private func loadCurrent() {
        work?.cancel()
        releaseContent()
        updateHeader()
        showStatus(L("正在载入预览…"))
        window.contentView?.layoutSubtreeIfNeeded()
        window.orderFrontRegardless()
        let item = items[index]
        let task = BlockOperation()
        task.addExecutionBlock { [weak self, weak task] in
            guard let task, !task.isCancelled else { return }
            let content = ClipboardDocumentPreview.load(item)
            guard !task.isCancelled else { return }
            DispatchQueue.main.async { [weak self, weak task] in
                guard let self, let task, self.work === task, !task.isCancelled else { return }
                self.work = nil
                self.display(content)
            }
        }
        work = task
        reader.addOperation(task)
    }

    private func display(_ content: ClipboardDocumentPreview.Content) {
        switch content {
        case .pdf(let document):
            let pdf = PDFView(frame: viewport.bounds)
            pdf.identifier = .init("documentPreviewPDF")
            pdf.delegate = self
            pdf.displayMode = .singlePageContinuous
            pdf.displayDirection = .vertical
            install(pdf)
            pdf.document = document
            pdf.autoScales = true
        case .markdown(let content):
            let scroll = NSTextView.scrollableTextView()
            guard let text = scroll.documentView as? NSTextView else { showStatus(L("无法显示文本预览。")); return }
            text.identifier = .init("documentPreviewMarkdown")
            text.isEditable = false
            text.isSelectable = false
            text.usesAdaptiveColorMappingForDarkAppearance = true
            text.textContainerInset = NSSize(width: 10, height: 12)
            text.backgroundColor = .textBackgroundColor
            scroll.borderType = .noBorder
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            install(scroll)
            text.textStorage?.setAttributedString(content)
            text.scrollRangeToVisible(NSRange(location: 0, length: 0))
        case .quickLook(let url):
            guard let quickLook = QLPreviewView(frame: viewport.bounds, style: .normal) else {
                showStatus(L("此文件无法使用系统快速查看。"))
                return
            }
            quickLook.identifier = .init("documentPreviewQuickLook")
            quickLook.autostarts = false
            quickLook.shouldCloseWithWindow = false
            install(quickLook)
            quickLook.previewItem = url as NSURL
        case .unavailable(let reason):
            showStatus(reason.isEmpty ? L("此文件暂时无法预览。") : reason)
        }
    }

    // A PDF link must not open another app while the user is choosing a paste.
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {}

    private func install(_ view: NSView) {
        status.isHidden = true
        view.frame = viewport.bounds
        view.autoresizingMask = [.width, .height]
        viewport.addSubview(view)
        displayed = view
    }

    private func showStatus(_ message: String) {
        status.stringValue = message
        status.isHidden = false
    }

    private func releaseContent() {
        if let quickLook = displayed as? QLPreviewView { quickLook.close() }
        if let pdf = displayed as? PDFView {
            pdf.delegate = nil
            pdf.document = nil
        }
        if let scroll = displayed as? NSScrollView { scroll.documentView = nil }
        displayed?.removeFromSuperview()
        displayed = nil
    }

    func hide() {
        work?.cancel()
        work = nil
        window.orderOut(nil)
        releaseContent()
        items = []
        index = 0
        selectionID = nil
        title.stringValue = ""
        title.toolTip = nil
        status.stringValue = ""
    }

    deinit {
        work?.cancel()
        releaseContent()
        window.orderOut(nil)
    }

    static func frame(beside anchor: NSRect, in visibleFrame: NSRect) -> NSRect? {
        guard visibleFrame.width >= 90, visibleFrame.height >= 90 else { return nil }
        func fit(_ space: CGSize) -> CGSize {
            CGSize(width: min(650, space.width), height: min(560, space.height))
        }
        if let side = PreviewPlacement.adjacent(to: anchor, in: visibleFrame, fitting: { space in
            space.width >= 300 && space.height >= 190 ? fit(space) : nil
        }) { return side }
        return PreviewPlacement.overResults(of: anchor, in: visibleFrame, fitting: fit)
    }
}
