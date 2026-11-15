import AppKit
import SwiftUI

struct ToastContent {
    enum Kind { case success, failure }
    let kind: Kind
    let message: String
    let actionTitle: String
    let action: () -> Void
}

private struct ToastView: View {
    let content: ToastContent
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: content.kind == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(content.kind == .success ? Color.green : Color.orange)
            Text(content.message).font(.callout).lineLimit(2)
            Button(content.actionTitle) { content.action(); dismiss() }
                .buttonStyle(.link)
                .font(.callout.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Floating micro-toast shown beside the widget.
@MainActor
final class ToastController {
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    func show(_ content: ToastContent, near anchor: NSRect, duration: TimeInterval) {
        hide()
        let host = NSHostingView(rootView: ToastView(content: content) { [weak self] in self?.hide() })
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)

        let panel = NSPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        panel.setFrameOrigin(Self.origin(for: size, near: anchor))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
        self.panel = panel

        NSAccessibility.post(element: host, notification: .announcementRequested,
                             userInfo: [.announcement: content.message, .priority: NSAccessibilityPriorityLevel.high.rawValue])

        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            if !Task.isCancelled { self?.hide() }
        }
    }

    func hide() {
        dismissTask?.cancel()
        guard let panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; panel.animator().alphaValue = 0 }, completionHandler: { MainActor.assumeIsolated { panel.orderOut(nil) } })
    }

    /// Below the widget, flipping above / clamping horizontally to stay on screen.
    static func origin(for size: CGSize, near anchor: NSRect) -> CGPoint {
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        var x = anchor.midX - size.width / 2
        var y = anchor.minY - size.height - 4
        if y < screen.minY + 8 { y = anchor.maxY + 4 }
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        return CGPoint(x: x, y: y)
    }
}
