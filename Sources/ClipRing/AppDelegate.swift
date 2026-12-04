import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let history = ClipboardHistory()
    private let searchIndex = ClipboardSearchIndex()
    private lazy var panel = HistoryPanel()
    private lazy var searchPanel: SearchPanel = SearchPanel(
        onQuery: { [weak self] query in
            guard let self, self.searchQuery != nil else { return }
            if self.searchQuery != query {
                self.searchPanel.update(results: [], isIndexing: true)
            }
            self.searchQuery = query
            self.refreshSearchResults()
        },
        onSubmit: { [weak self] entry in self?.finishSelection(entry) },
        onCancel: { [weak self] in self?.dismissHistory() }
    )
    private lazy var guide = GuideWindow { [weak self] in self?.requestAccess() }
    private lazy var monitor = GestureMonitor(
        onOpen: { [weak self] in self?.openHistory() ?? false },
        onNext: { [weak self] in self?.nextEntry() },
        onCommit: { [weak self] in self?.commitSelection() },
        onCancel: { [weak self] in self?.dismissHistory() },
        onSearch: { [weak self] in self?.openSearch() }
    )
    private var statusItem: NSStatusItem!
    private let stateItem = NSMenuItem()
    private let countItem = NSMenuItem()
    private let eraseItem = NSMenuItem()
    private var monitoring = false
    private var permissionTimer: Timer?
    private var snapshot: [ClipboardEntry] = []
    private var index = 0
    private var target: pid_t?
    private var searchQuery: String?
    private var pendingPaste: UUID?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        searchIndex.onUpdate = { [weak self] in self?.refreshSearchResults() }
        history.onEntriesChanged = { [weak self] entries in self?.searchIndex.update(entries) }
        searchIndex.update(history.entries)
        history.start()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(activeAppChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(interruptSelection), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(interruptSelection), name: NSWorkspace.willSleepNotification, object: nil)
        updatePermission()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.updatePermission() }
        if !UserDefaults.standard.bool(forKey: "hasShownGuide") || !monitoring {
            showGuide()
            UserDefaults.standard.set(true, forKey: "hasShownGuide")
        }
    }

    private func installMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "剪贴环")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = "剪贴环 · 长按 ⌘V 查看历史"
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        stateItem.isEnabled = false
        countItem.isEnabled = false
        menu.addItem(stateItem)
        menu.addItem(countItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "使用说明与权限…", action: #selector(showGuide), keyEquivalent: "").target = self
        eraseItem.title = "清空历史记录…"
        eraseItem.action = #selector(clearHistory)
        eraseItem.target = self
        menu.addItem(eraseItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出剪贴环", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        stateItem.title = monitoring ? "剪贴环" : "剪贴环 · 快捷键待启用"
        countItem.title = "已保存 \(history.entries.count) 条记录"
        eraseItem.isEnabled = !history.entries.isEmpty
    }

    private func updatePermission() {
        let trusted = AXIsProcessTrusted()
        if trusted && !monitoring {
            monitoring = monitor.start()
        } else if !trusted && monitoring {
            monitor.stop()
            monitoring = false
            if searchQuery != nil { dismissHistory() }
        }
        guide.update(ready: monitoring, trusted: trusted)
    }

    private func requestAccess() {
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func showGuide() {
        pendingPaste = nil
        monitor.cancelGesture()
        if searchQuery != nil { dismissHistory() }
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
        alert.messageText = "清空全部 \(history.entries.count) 条历史记录？"
        alert.informativeText = "清空后无法恢复。系统剪贴板仍会保留当前内容。"
        alert.addButton(withTitle: "取消")
        let erase = alert.addButton(withTitle: "清空记录")
        erase.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn { history.clear() }
    }

    private func openHistory() -> Bool {
        guard searchQuery == nil else { return false }
        pendingPaste = nil
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        target = app.processIdentifier
        snapshot = history.entries
        index = 0
        panel.show(entries: snapshot, selected: index)
        return true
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
            self.panel.hide()
            self.snapshot.removeAll()
            self.searchPanel.show()
        }
    }

    private func refreshSearchResults() {
        guard let searchQuery else { return }
        searchIndex.search(searchQuery) { [weak self] results in
            guard let self, self.searchQuery == searchQuery else { return }
            self.searchPanel.update(results: results, isIndexing: self.searchIndex.isIndexing)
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
        pendingPaste = nil
        if target == nil || target != NSWorkspace.shared.frontmostApplication?.processIdentifier {
            monitor.cancelGesture()
            if searchQuery != nil { dismissHistory() }
        }
    }

    @objc private func interruptSelection(_ notification: Notification) {
        pendingPaste = nil
        monitor.cancelGesture()
        if searchQuery != nil { dismissHistory() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        monitor.stop()
        history.stop()
    }
}
