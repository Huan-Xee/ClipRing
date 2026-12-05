import AppKit
import ApplicationServices

enum ShortcutStatus {
    case needsPermission, reconnecting, ready

    static func refresh(trusted: Bool, connect: () -> Bool, disconnect: () -> Void) -> Self {
        guard trusted else {
            disconnect()
            return .needsPermission
        }
        return connect() ? .ready : .reconnecting
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let searchIndex = ClipboardSearchIndex()
    private let appearance = HistoryAppearance()
    private lazy var history = ClipboardHistory(retentionDuration: { [appearance] in appearance.retentionDuration })
    private lazy var finderImagePaste = FinderImagePaste(history: history)
    private lazy var panel = HistoryPanel()
    private lazy var appearanceWindow = AppearanceWindow(appearance: appearance, onRetentionChange: { [weak self] in
        self?.history.applyRetentionPolicy()
    }) { [weak self] in
        self?.applyPanelAppearance()
    }
    private lazy var searchPanel: SearchPanel = makeSearchPanel()

    private func makeSearchPanel() -> SearchPanel {
        SearchPanel(
            onQuery: { [weak self] query in
                guard let self, self.searchQuery != nil else { return }
                if self.searchQuery != query {
                    self.searchPanel.update(results: [], isIndexing: true, allEntries: self.history.entries)
                }
                self.searchQuery = query
                self.refreshSearchResults()
            },
            onSubmit: { [weak self] selected in
                guard let self else { return }
                self.finishSelection(self.history.entries.first { $0.id == selected.id })
            },
            onCancel: { [weak self] in self?.dismissHistory() },
            onToggleFavorite: { [weak self] id in self?.history.toggleFavorite(id) },
            onDelete: { [weak self] id in self?.history.delete(id) }
        )
    }
    private lazy var guide = GuideWindow { [weak self] in self?.requestAccess() ?? false }
    private lazy var monitor = GestureMonitor(
        onOpen: { [weak self] in self?.openHistory() ?? false },
        onNext: { [weak self] in self?.nextEntry() },
        onCommit: { [weak self] in self?.commitSelection() },
        onCancel: { [weak self] in self?.dismissHistory() },
        onSearch: { [weak self] in self?.openSearch() },
        holdDuration: { [appearance] in appearance.holdDuration },
        canCapture: { !(NSApp.isActive && NSApp.keyWindow is HoldPracticeWindow) },
        onShortPaste: { [weak self] in self?.shortFinderPaste() ?? false }
    )
    private var statusItem: NSStatusItem!
    private let stateItem = NSMenuItem()
    private let countItem = NSMenuItem()
    private let eraseItem = NSMenuItem()
    private var permissionTimer: Timer?
    private var snapshot: [ClipboardEntry] = []
    private var index = 0
    private var target: pid_t?
    private var searchQuery: String?
    private var pendingPaste: UUID?
    private var focusSession = UUID()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = makeMenuBarIcon()
        installMenu()
        NotificationCenter.default.addObserver(self, selector: #selector(changeLanguage),
                                               name: .pasteBackLanguageChanged, object: nil)
        searchIndex.onUpdate = { [weak self] in self?.refreshSearchResults() }
        history.onEntriesChanged = { [weak self] entries in self?.historyChanged(entries) }
        searchIndex.update(history.entries)
        history.start()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(activeAppChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(interruptSelection), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(interruptSelection), name: NSWorkspace.willSleepNotification, object: nil)
        let initialStatus = updatePermission()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.updatePermission() }
        if !UserDefaults.standard.bool(forKey: "hasShownGuide") || initialStatus != .ready {
            guide.show()
            UserDefaults.standard.set(true, forKey: "hasShownGuide")
        }
    }

    private func installMenu() {
        statusItem.menu?.removeAllItems()
        statusItem.button?.toolTip = L("PasteBack · 长按 ⌘V 查看历史")
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        stateItem.isEnabled = false
        countItem.isEnabled = false
        menu.addItem(stateItem)
        menu.addItem(countItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: L("设置…"), action: #selector(showAppearance), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("使用说明与权限…"), action: #selector(showGuide), keyEquivalent: "").target = self
        eraseItem.title = L("清空历史记录…")
        eraseItem.action = #selector(clearHistory)
        eraseItem.target = self
        menu.addItem(eraseItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: L("退出 PasteBack"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        statusItem.menu = menu
    }

    @objc private func changeLanguage() {
        if target != nil {
            monitor.cancelGesture()
            dismissHistory()
        }
        panel = HistoryPanel()
        searchPanel = makeSearchPanel()
        guide.refreshLanguage()
        installMenu()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        history.applyRetentionPolicy()
        switch updatePermission() {
        case .ready: stateItem.title = "PasteBack"
        case .needsPermission: stateItem.title = L("PasteBack · 等待辅助功能授权")
        case .reconnecting: stateItem.title = L("PasteBack · 快捷键正在重连")
        }
        countItem.title = L("已保存 %ld 条记录", history.entries.count)
        eraseItem.isEnabled = !history.entries.isEmpty
    }

    @discardableResult
    private func updatePermission() -> ShortcutStatus {
        let status = ShortcutStatus.refresh(trusted: AXIsProcessTrusted(), connect: monitor.start) {
            monitor.stop()
            pendingPaste = nil
            if searchQuery != nil { dismissHistory() }
        }
        guide.update(status)
        return status
    }

    private func requestAccess() -> Bool {
        let status = updatePermission()
        guard status == .needsPermission else { return status == .ready }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        return false
    }

    @objc private func showAppearance() {
        pendingPaste = nil
        monitor.cancelGesture()
        if searchQuery != nil { dismissHistory() }
        appearanceWindow.show()
    }

    @objc private func showGuide() {
        pendingPaste = nil
        monitor.cancelGesture()
        if searchQuery != nil { dismissHistory() }
        updatePermission()
        guide.show()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showGuide()
        return true
    }

    @objc private func clearHistory() {
        pendingPaste = nil
        monitor.cancelGesture()
        if searchQuery != nil { dismissHistory() }
        let alert = NSAlert()
        alert.messageText = L("清空全部 %ld 条历史记录？", history.entries.count)
        alert.informativeText = history.entries.contains(where: \.isFavorite)
            ? L("这也会删除收藏的记录。清空后无法恢复。系统剪贴板仍会保留当前内容。")
            : L("清空后无法恢复。系统剪贴板仍会保留当前内容。")
        alert.addButton(withTitle: L("取消"))
        let erase = alert.addButton(withTitle: L("清空记录"))
        erase.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn { history.clear() }
    }

    private func applyPanelAppearance() {
        let frosted = appearance.usesFrostedGlass
        let transparency = appearance.transparency
        panel.setFrostedGlass(frosted)
        panel.setGlassTransparency(transparency)
        searchPanel.setFrostedGlass(frosted)
        searchPanel.setGlassTransparency(transparency)
    }

    private func shortFinderPaste() -> Bool {
        guard searchQuery == nil, let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == "com.apple.finder" else { return false }
        let pid = app.processIdentifier
        let session = focusSession
        return finderImagePaste.handleIfNeeded(isCurrent: { [weak self] in
            self?.focusSession == session && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }, isEditing: { FinderImagePaste.isEditingText(in: pid) }, paste: GestureMonitor.paste)
    }

    private func openHistory() -> Bool {
        guard searchQuery == nil else { return false }
        focusSession = UUID()
        pendingPaste = nil
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        history.applyRetentionPolicy()
        target = app.processIdentifier
        snapshot = history.entries
        index = 0
        applyPanelAppearance()
        panel.show(entries: snapshot, selected: index)
        return true
    }

    private func historyChanged(_ entries: [ClipboardEntry]) {
        countItem.title = L("已保存 %ld 条记录", entries.count)
        eraseItem.isEnabled = !entries.isEmpty
        if target != nil {
            let live = Set(entries.map(\.id))
            if searchQuery != nil {
                searchPanel.removeUnavailableEntries(live)
            } else if snapshot.indices.contains(index) {
                let selected = snapshot[index].id
                let previousCount = snapshot.count
                snapshot.removeAll { !live.contains($0.id) }
                if snapshot.count != previousCount {
                    if let nextIndex = snapshot.firstIndex(where: { $0.id == selected }) {
                        index = nextIndex
                        panel.show(entries: snapshot, selected: index, keepAnchor: true)
                    } else {
                        // Releasing V must never paste a neighbor of an expired selection.
                        monitor.cancelGesture()
                    }
                }
            }
        }
        searchIndex.update(entries)
    }

    private func openSearch() {
        guard let target, searchQuery == nil else { return }
        searchQuery = ""
        // Let the event tap finish consuming the shortcut before assigning keyboard focus.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.searchQuery != nil, self.target == target else { return }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target else {
                self.dismissHistory()
                return
            }
            let anchor = self.panel.presentationFrame
            let selectedID = self.snapshot.indices.contains(self.index) ? self.snapshot[self.index].id : nil
            self.panel.hide()
            self.snapshot.removeAll()
            self.searchPanel.show(anchoredTo: anchor, selecting: selectedID)
        }
    }

    private func refreshSearchResults() {
        guard let searchQuery else { return }
        searchIndex.search(searchQuery) { [weak self] results in
            guard let self, self.searchQuery == searchQuery else { return }
            self.searchPanel.update(results: results, isIndexing: self.searchIndex.isIndexing, allEntries: self.history.entries)
        }
    }

    private func nextEntry() {
        guard !snapshot.isEmpty else { return }
        index = (index + 1) % snapshot.count
        panel.select(index)
    }

    private func commitSelection() {
        let entry = snapshot.indices.contains(index) ? snapshot[index] : nil
        finishSelection(entry)
    }

    private func finishSelection(_ entry: ClipboardEntry?) {
        let destination = target
        dismissHistory()
        guard let entry, let destination, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == destination else { return }
        let request = UUID()
        pendingPaste = request
        let change = NSPasteboard.general.changeCount
        history.preparePaste(entry, forFinder: app.bundleIdentifier == "com.apple.finder") { [weak self] prepared in
            guard let self,
                  self.pendingPaste == request,
                  NSPasteboard.general.changeCount == change,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == destination else { return }
            self.pendingPaste = nil
            guard self.history.writePreparedItems(prepared) else { NSSound.beep(); return }
            GestureMonitor.paste()
        }
    }

    private func dismissHistory() {
        if searchQuery != nil {
            searchQuery = nil
            searchPanel.hide()
        }
        panel.hide()
        snapshot.removeAll()
        target = nil
    }

    @objc private func activeAppChanged(_ notification: Notification) {
        focusSession = UUID()
        pendingPaste = nil
        if searchQuery != nil && searchPanel.isDraggingFiles { return }
        if target == nil || target != NSWorkspace.shared.frontmostApplication?.processIdentifier {
            monitor.cancelGesture()
            if searchQuery != nil { dismissHistory() }
        }
    }

    @objc private func interruptSelection(_ notification: Notification) {
        focusSession = UUID()
        pendingPaste = nil
        monitor.cancelGesture()
        if searchQuery != nil { dismissHistory() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        monitor.stop()
        history.stop()
    }
}
