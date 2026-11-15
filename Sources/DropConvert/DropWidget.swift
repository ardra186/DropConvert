import AppKit
import DropConvertCore

enum WidgetState: Equatable {
    case idle
    case dragValid(count: Int)
    case dragUnsupported
    case selecting
    case converting(fraction: Double, completed: Int, total: Int)
    case complete
    case error
}

@MainActor
protocol DropWidgetDelegate: AnyObject {
    func widget(_ widget: DropWidgetView, analyze urls: [URL]) -> DropAnalysis
    func widget(_ widget: DropWidgetView, didDrop analysis: DropAnalysis, instant: Bool)
    func widgetDidClick(_ widget: DropWidgetView)
    func widgetDidDoubleClick(_ widget: DropWidgetView)
    func widgetMenu(_ widget: DropWidgetView) -> NSMenu
    func widgetDidMove(_ widget: DropWidgetView)
}

/// Borderless, non-activating panel hosting the 68×68 squircle.
final class DropWidgetPanel: NSPanel {
    static let squircle: CGFloat = 68
    static let margin: CGFloat = 14      // room for the 1.08× scale, ring, badge and shadow
    static var panelSize: CGFloat { squircle + margin * 2 }

    let widget: DropWidgetView

    init() {
        let size = Self.panelSize
        widget = DropWidgetView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        super.init(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false               // the squircle draws its own shadow, so the panel's bounds don't show
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isMovable = false               // we move it ourselves so clicks and drags can be told apart
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        contentView = widget
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func apply(level: WidgetLevel) {
        switch level {
        case .desktop:
            // Above wallpaper and desktop icons, below every app window.
            self.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        case .floating:
            self.level = .floating
        }
    }
}

final class DropWidgetView: NSView {
    weak var delegate: DropWidgetDelegate?

    private let effect = NSVisualEffectView()
    private let glyph = NSImageView()
    private let ring = CAShapeLayer()
    private let track = CAShapeLayer()
    private let border = CAShapeLayer()
    private let badge = NSTextField(labelWithString: "")
    private let hoverLabel = NSTextField(labelWithString: "")
    private let tooltip = NSTextField(labelWithString: "Unsupported")
    private var pendingAnalysis: DropAnalysis?
    private var hovering = false { didSet { updateAppearance(animated: true) } }
    private var mouseDownScreen: CGPoint?
    private var windowOriginAtDown: CGPoint?
    private var didDrag = false

    private(set) var state: WidgetState = .idle

    private var squircleRect: NSRect {
        let m = DropWidgetPanel.margin
        return bounds.insetBy(dx: m, dy: m)
    }

    private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
        setup()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        let r = squircleRect
        let radius: CGFloat = 18

        // Container that we scale for the drag-over state. Shadow lives on it.
        let container = NSView(frame: r)
        container.wantsLayer = true
        container.layer?.shadowColor = NSColor.black.cgColor
        container.layer?.shadowOpacity = 0.25
        container.layer?.shadowRadius = 6
        container.layer?.shadowOffset = CGSize(width: 0, height: -2)
        container.layer?.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: r.size), cornerWidth: radius, cornerHeight: radius, transform: nil)
        addSubview(container)
        self.container = container

        effect.frame = container.bounds
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = radius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        container.addSubview(effect)

        let path = CGPath(roundedRect: container.bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil)
        border.path = path
        border.fillColor = nil
        border.lineWidth = 1
        container.layer?.addSublayer(border)

        // Progress ring traces the squircle perimeter, starting at top-centre.
        let ringPath = Self.perimeterPath(in: container.bounds.insetBy(dx: 1.5, dy: 1.5), radius: radius - 1)
        for l in [track, ring] {
            l.path = ringPath
            l.fillColor = nil
            l.lineWidth = 3
            l.lineCap = .round
            l.strokeEnd = l === track ? 1 : 0
            l.isHidden = true
            container.layer?.addSublayer(l)
        }

        glyph.frame = container.bounds.insetBy(dx: 18, dy: 18)
        glyph.imageScaling = .scaleProportionallyUpOrDown
        glyph.contentTintColor = .labelColor
        container.addSubview(glyph)

        hoverLabel.frame = NSRect(x: 0, y: 6, width: r.width, height: 14)
        hoverLabel.alignment = .center
        hoverLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        hoverLabel.textColor = .secondaryLabelColor
        hoverLabel.isHidden = true
        container.addSubview(hoverLabel)

        badge.font = .systemFont(ofSize: 11, weight: .bold)
        badge.textColor = .white
        badge.alignment = .center
        badge.wantsLayer = true
        badge.drawsBackground = false
        badge.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        badge.layer?.cornerRadius = 9
        badge.isHidden = true
        addSubview(badge)

        tooltip.font = .systemFont(ofSize: 10, weight: .medium)
        tooltip.textColor = .white
        tooltip.alignment = .center
        tooltip.wantsLayer = true
        tooltip.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.9).cgColor
        tooltip.layer?.cornerRadius = 4
        tooltip.frame = NSRect(x: (bounds.width - 76) / 2, y: 0, width: 76, height: 14)
        tooltip.isHidden = true
        addSubview(tooltip)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("DropConvert drop target")
        setAccessibilityHelp("Drop files here to convert them. Double-click to choose files.")

        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        updateAppearance(animated: false)
    }

    private var container: NSView!

    /// Rounded-rect path that starts at the top-centre and runs clockwise, so strokeEnd fills like a clock.
    static func perimeterPath(in r: CGRect, radius: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.midX, y: r.maxY))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: radius)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: radius)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: radius)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: radius)
        p.closeSubpath()
        return p
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance(animated: false)
    }

    // MARK: - State

    func setState(_ new: WidgetState) {
        let old = state
        state = new
        if case .converting = old, case .converting = new {
            updateProgress()   // avoid re-running the full transition on every progress tick
            return
        }
        updateAppearance(animated: true)
        if new == .dragUnsupported { shake() }
    }

    private func symbol(_ name: String, _ size: CGFloat = 26, color: NSColor? = nil) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        glyph.contentTintColor = color ?? .labelColor
        return img
    }

    private func updateAppearance(animated: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            border.strokeColor = NSColor.white.withAlphaComponent(0.18).cgColor
            track.strokeColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
            ring.strokeColor = NSColor.controlAccentColor.cgColor
            badge.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        }

        var scale: CGFloat = 1
        var opacity: Float = hovering ? 1 : 0.75
        var ringColor = NSColor.controlAccentColor
        var showRing = false
        badge.isHidden = true
        tooltip.isHidden = true
        hoverLabel.isHidden = true
        border.lineWidth = 1

        switch state {
        case .idle:
            glyph.image = symbol("arrow.triangle.2.circlepath")
            setAccessibilityValue("Idle")
        case .dragValid(let count):
            scale = 1.08
            opacity = 1
            glyph.image = symbol("arrow.down.doc", color: .controlAccentColor)
            border.lineWidth = 2
            effectiveAppearance.performAsCurrentDrawingAppearance { border.strokeColor = NSColor.controlAccentColor.cgColor }
            showBadge("+\(count)")
        case .dragUnsupported:
            opacity = 1
            glyph.image = symbol("nosign", color: .systemOrange)
            tooltip.isHidden = false
        case .selecting:
            opacity = 1
            glyph.image = symbol("arrow.triangle.2.circlepath", color: .controlAccentColor)
            border.lineWidth = 2
            effectiveAppearance.performAsCurrentDrawingAppearance { border.strokeColor = NSColor.controlAccentColor.cgColor }
        case .converting:
            opacity = 1
            showRing = true
            glyph.image = symbol("arrow.triangle.2.circlepath", 22)
            updateProgress()
        case .complete:
            opacity = 1
            glyph.image = symbol("checkmark.circle.fill", 28, color: .systemGreen)
            ringColor = .systemGreen
            setAccessibilityValue("Conversion complete")
        case .error:
            opacity = 1
            glyph.image = symbol("exclamationmark.triangle.fill", 26, color: .systemOrange)
            setAccessibilityValue("Conversion failed")
        }
        ring.strokeColor = ringColor.cgColor
        ring.isHidden = !showRing
        track.isHidden = !showRing

        let apply = {
            self.container.layer?.opacity = opacity
            let t = CATransform3DMakeScale(scale, scale, 1)
            // Scale around the centre of the container.
            self.container.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            self.container.layer?.position = CGPoint(x: self.squircleRect.midX, y: self.squircleRect.midY)
            self.container.layer?.transform = t
        }
        if animated && !Self.reduceMotion {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.15)
            apply()
            CATransaction.commit()
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            apply()
            CATransaction.commit()
        }
    }

    private func updateProgress() {
        guard case .converting(let fraction, let completed, let total) = state else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Self.reduceMotion ? 0 : 0.2)
        ring.strokeEnd = fraction
        CATransaction.commit()
        hoverLabel.stringValue = total > 1 ? "\(min(completed + 1, total))/\(total)" : "\(Int(fraction * 100))%"
        hoverLabel.isHidden = !hovering
        glyph.alphaValue = hovering ? 0.35 : 1
        setAccessibilityValue("Converting, \(Int(fraction * 100)) percent")
    }

    private func showBadge(_ text: String) {
        badge.stringValue = text
        badge.sizeToFit()
        let w = max(badge.frame.width + 10, 18)
        let r = squircleRect
        badge.frame = NSRect(x: r.maxX - w + 6, y: r.maxY - 12, width: w, height: 18)
        badge.isHidden = false
    }

    private func shake() {
        guard !Self.reduceMotion, let layer = container.layer else { return }
        let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
        a.values = [0, -6, 6, -4, 4, -2, 0]
        a.duration = 0.35
        layer.add(a, forKey: "shake")
    }

    // MARK: - Mouse

    override func mouseEntered(with event: NSEvent) { hovering = true; if case .converting = state { updateProgress() } }
    override func mouseExited(with event: NSEvent) { hovering = false; if case .converting = state { updateProgress() } }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownScreen = NSEvent.mouseLocation
        windowOriginAtDown = window?.frame.origin
        didDrag = false
        if event.clickCount == 2 { delegate?.widgetDidDoubleClick(self) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownScreen, let origin = windowOriginAtDown, let window else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - start.x, dy = now.y - start.y
        if !didDrag && hypot(dx, dy) < 3 { return }
        didDrag = true
        window.setFrameOrigin(CGPoint(x: origin.x + dx, y: origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownScreen = nil }
        if didDrag {
            delegate?.widgetDidMove(self)
        } else if event.clickCount == 1 {
            delegate?.widgetDidClick(self)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = delegate?.widgetMenu(self) else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func accessibilityPerformPress() -> Bool {
        delegate?.widgetDidDoubleClick(self)
        return true
    }

    // MARK: - Drag & drop

    private func fileURLs(from info: NSDraggingInfo) -> [URL] {
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: opts) as? [URL]) ?? []
    }

    private var isBusy: Bool {
        if case .converting = state { return true }
        return false
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isBusy, let delegate else { return [] }
        let analysis = delegate.widget(self, analyze: fileURLs(from: sender))
        pendingAnalysis = analysis
        if analysis.isEmpty {
            setState(.dragUnsupported)
            return []
        }
        setState(.dragValid(count: analysis.fileCount))
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isBusy, let a = pendingAnalysis, !a.isEmpty else { return [] }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if !isBusy { setState(.idle) }
        pendingAnalysis = nil
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        // Unsupported drop: cancel cleanly back to idle.
        if state == .dragUnsupported { setState(.idle) }
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        pendingAnalysis.map { !$0.isEmpty } ?? false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let analysis = pendingAnalysis, !analysis.isEmpty else { return false }
        pendingAnalysis = nil
        let instant = NSEvent.modifierFlags.contains(.option)
        delegate?.widget(self, didDrop: analysis, instant: instant)
        return true
    }
}
