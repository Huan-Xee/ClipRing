import AppKit

/// Only the backdrop belongs in this view. Titles, thumbnails and selection
/// are drawn above it so a transparency change never fades clipboard contents.
final class HistoryGlassBackground: NSView {
    private var material: NSView
    private let backing = NSView()
    private let blendingMode: NSVisualEffectView.BlendingMode
    private var transparency = HistoryAppearance.defaultTransparency
    private var usesFrostedGlass = HistoryAppearance.defaultUsesFrostedGlass

    override convenience init(frame: NSRect) {
        self.init(frame: frame, blendingMode: .behindWindow)
    }

    init(frame: NSRect, blendingMode: NSVisualEffectView.BlendingMode) {
        self.blendingMode = blendingMode
        material = Self.makeMaterial(frosted: HistoryAppearance.defaultUsesFrostedGlass, blendingMode: blendingMode)
        super.init(frame: frame)

        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        backing.wantsLayer = true
        backing.identifier = .init("history-backing")
        for view in [material, backing] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        updateColors()
        applyTransparency()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    private static func makeMaterial(frosted: Bool, blendingMode: NSVisualEffectView.BlendingMode) -> NSView {
        let view: NSView
        // Resolve the public class at runtime so a build with a pre-26 SDK can
        // still use native Liquid Glass on a newer macOS release.
        if !frosted, #available(macOS 26.0, *), let glassType = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let glass = glassType.init(frame: .zero)
            glass.setValue(16.0, forKey: "cornerRadius")
            glass.setValue(1, forKey: "style") // NSGlassEffectViewStyleClear
            glass.setValue(NSView(frame: .zero), forKey: "contentView")
            view = glass
        } else {
            let effect = NSVisualEffectView(frame: .zero)
            effect.material = frosted ? .sidebar : .popover
            effect.blendingMode = blendingMode
            effect.state = .active
            view = effect
        }
        view.identifier = .init("history-material")
        return view
    }

    func setFrostedGlass(_ enabled: Bool) {
        guard usesFrostedGlass != enabled else { return }
        usesFrostedGlass = enabled
        let replacement = Self.makeMaterial(frosted: enabled, blendingMode: blendingMode)
        replacement.frame = bounds
        replacement.autoresizingMask = [.width, .height]
        replacement.setAccessibilityElement(false)
        replaceSubview(material, with: replacement)
        material = replacement
        applyTransparency()
    }

    func setTransparency(_ percent: Int) {
        transparency = min(100, max(0, percent))
        applyTransparency()
    }

    @objc private func accessibilityOptionsChanged(_ notification: Notification) {
        applyTransparency()
    }

    private func applyTransparency() {
        let effective = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 0 : transparency
        let opacity = 1 - CGFloat(effective) / 100
        material.isHidden = effective == 0
        material.alphaValue = opacity
        backing.alphaValue = opacity
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            backing.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(1).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}
