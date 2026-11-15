import AppKit
import DropConvertCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppController: NSObject, NSApplicationDelegate, DropWidgetDelegate, NSPopoverDelegate, NSMenuDelegate {
    private let prefs = Preferences.shared
    private var engine: ConversionEngine
    private let panel = DropWidgetPanel()
    private var widget: DropWidgetView { panel.widget }
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var settingsWindow: NSWindow?
    private let toast = ToastController()
    private let progressModel = ProgressModel()

    private var conversionTask: Task<Void, Never>?
    private var resetTask: Task<Void, Never>?
    private var lastRun: (jobs: [ConversionJob], options: ConversionOptions, results: [ConversionResult])?
    private var pendingOpenURLs: [URL] = []
    private var launched = false

    override init() {
        engine = ConversionEngine(ffmpegPath: Preferences.shared.resolvedFFmpeg)
        super.init()
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        widget.delegate = self
        panel.apply(level: prefs.widgetLevel)
        placeWidget()
        if prefs.showWidget { panel.orderFrontRegardless() }
        updateStatusItem()
        installMainMenu()

        prefs.onChange = { [weak self] in self?.preferencesChanged() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.placeWidget() }
        }
        launched = true
        if !pendingOpenURLs.isEmpty { handle(urls: pendingOpenURLs, instant: false); pendingOpenURLs = [] }
    }

    /// Files dropped on the Dock icon, opened via "Open With", or a Desktop alias.
    func application(_ application: NSApplication, open urls: [URL]) {
        if launched { handle(urls: urls, instant: NSEvent.modifierFlags.contains(.option)) } else { pendingOpenURLs += urls }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !panel.isVisible { prefs.showWidget = true }
        return true
    }

    private func preferencesChanged() {
        panel.apply(level: prefs.widgetLevel)
        if prefs.showWidget { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
        updateStatusItem()
        if engine.media.ffmpegPath != prefs.resolvedFFmpeg {
            engine = ConversionEngine(ffmpegPath: prefs.resolvedFFmpeg)
        }
    }

    /// Standard Edit menu so ⌘C/⌘V work in Settings text fields; ⌘, and ⌘Q while active.
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit DropConvert", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    // MARK: - Widget placement

    private func screenForWidget() -> NSScreen {
        NSScreen.screens.first { $0.frame.contains(CGPoint(x: panel.frame.midX, y: panel.frame.midY)) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func placeWidget() {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let size = DropWidgetPanel.panelSize
        let vf = screen.visibleFrame
        var origin = prefs.widgetOrigin(for: screen) ?? CGPoint(x: vf.maxX - size - 24, y: vf.maxY - size - 24)
        // Keep it on-screen if the saved spot is no longer visible.
        origin.x = min(max(origin.x, vf.minX), vf.maxX - size)
        origin.y = min(max(origin.y, vf.minY), vf.maxY - size)
        panel.setFrameOrigin(origin)
    }

    func widgetDidMove(_ widget: DropWidgetView) {
        let screen = screenForWidget()
        var f = panel.frame
        let vf = screen.visibleFrame
        if prefs.snapToEdges {
            let snap: CGFloat = 28, inset: CGFloat = 4
            if f.minX - vf.minX < snap { f.origin.x = vf.minX + inset - DropWidgetPanel.margin }
            if vf.maxX - f.maxX < snap { f.origin.x = vf.maxX - f.width - inset + DropWidgetPanel.margin }
            if f.minY - vf.minY < snap { f.origin.y = vf.minY + inset - DropWidgetPanel.margin }
            if vf.maxY - f.maxY < snap { f.origin.y = vf.maxY - f.height - inset + DropWidgetPanel.margin }
            if f.origin != panel.frame.origin {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.15
                    panel.animator().setFrame(f, display: true)
                }
            }
        }
        prefs.saveWidgetOrigin(f.origin, screen: screen)
    }

    // MARK: - DropWidgetDelegate

    func widget(_ widget: DropWidgetView, analyze urls: [URL]) -> DropAnalysis { engine.analyze(urls) }

    func widget(_ widget: DropWidgetView, didDrop analysis: DropAnalysis, instant: Bool) {
        present(analysis, instant: instant)
    }

    func widgetDidClick(_ widget: DropWidgetView) {
        switch widget.state {
        case .converting: showProgressPopover()
        case .error: showErrorDetails()
        default: break
        }
    }

    func widgetDidDoubleClick(_ widget: DropWidgetView) {
        if case .converting = widget.state { return }
        quickConvert()
    }

    func widgetMenu(_ widget: DropWidgetView) -> NSMenu {
        let m = NSMenu()
        m.addItem(withTitle: "Convert Files…", action: #selector(quickConvert), keyEquivalent: "").target = self
        let level = NSMenuItem(title: "Keep on Top", action: #selector(toggleFloating), keyEquivalent: "")
        level.state = prefs.widgetLevel == .floating ? .on : .off
        level.target = self
        m.addItem(level)
        m.addItem(withTitle: "Hide Widget", action: #selector(toggleWidget), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        m.addItem(withTitle: "Quit DropConvert", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return m
    }

    // MARK: - Drop handling

    private func handle(urls: [URL], instant: Bool) {
        let analysis = engine.analyze(urls)
        guard !analysis.isEmpty else {
            widget.setState(.dragUnsupported)
            scheduleReset(after: 1.2)
            return
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        present(analysis, instant: instant)
    }

    private func present(_ analysis: DropAnalysis, instant: Bool) {
        if case .converting = widget.state { NSSound.beep(); return }
        if instant {
            // ⌥-drop fast path: each category goes straight to its saved default.
            let jobs = analysis.groups.map { g in
                let preferred = prefs.defaultTargets[g.category]
                return ConversionJob(files: g.files, target: preferred.flatMap { g.targets.contains($0) ? $0 : nil } ?? g.targets[0])
            }
            start(jobs, options: prefs.options)
            return
        }
        widget.setState(.selecting)
        let model = PopoverModel(analysis: analysis, prefs: prefs)
        model.onConvert = { [weak self] jobs, options in
            self?.closePopover()
            self?.start(jobs, options: options)
        }
        model.onDismiss = { [weak self] in self?.closePopover() }
        showPopover(FormatPopoverView(model: model))
    }

    private func showPopover<V: View>(_ view: V) {
        closePopover()
        let p = NSPopover()
        p.behavior = .transient
        p.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        p.delegate = self
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        p.contentViewController = host
        // Prefer the side with more room; NSPopover flips further if needed.
        let vf = screenForWidget().visibleFrame
        let edge: NSRectEdge = panel.frame.midX > vf.midX ? .minX : .maxX
        let anchor = widget.bounds.insetBy(dx: DropWidgetPanel.margin, dy: DropWidgetPanel.margin)
        // Popovers inherit the parent's level; lift the widget so the popover isn't buried under app windows.
        panel.level = .floating
        NSApp.activate()   // the popover needs key focus for Return / Esc / number keys
        p.show(relativeTo: anchor, of: widget, preferredEdge: edge)
        p.contentViewController?.view.window?.makeKey()
        popover = p
    }

    private func closePopover() {
        popover?.close()
        popover = nil
        panel.apply(level: prefs.widgetLevel)
    }

    func popoverDidClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) === popover || popover == nil else { return }
        popover = nil
        panel.apply(level: prefs.widgetLevel)
        if widget.state == .selecting { widget.setState(.idle) }
    }

    // MARK: - Conversion

    private func start(_ jobs: [ConversionJob], options: ConversionOptions) {
        guard !jobs.isEmpty else { return }
        resetTask?.cancel()
        toast.hide()
        let effective = prefs.effectiveOptions(options)
        prefs.options = options   // remember popover tweaks as the new defaults
        let targetLabels = Set(jobs.map(\.target.label))
        progressModel.title = targetLabels.count == 1 ? "Converting to \(targetLabels.first!)" : "Converting"
        progressModel.fraction = 0
        progressModel.completed = 0
        progressModel.total = jobs.reduce(0) { $0 + ($1.target.isBatchMerge ? 1 : $1.files.count) }
        widget.setState(.converting(fraction: 0, completed: 0, total: progressModel.total))

        let engine = self.engine
        conversionTask = Task { [weak self] in
            let results = await engine.run(jobs, options: effective) { fraction, completed, total in
                Task { @MainActor in self?.updateProgress(fraction, completed, total) }
            }
            self?.finish(jobs: jobs, options: options, results: results)
        }
    }

    private func updateProgress(_ fraction: Double, _ completed: Int, _ total: Int) {
        guard case .converting = widget.state else { return }
        progressModel.fraction = fraction
        progressModel.completed = completed
        progressModel.total = total
        widget.setState(.converting(fraction: fraction, completed: completed, total: total))
    }

    private func cancelConversion() {
        conversionTask?.cancel()
        closePopover()
    }

    private func finish(jobs: [ConversionJob], options: ConversionOptions, results: [ConversionResult]) {
        conversionTask = nil
        closePopover()
        lastRun = (jobs, options, results)
        let outputs = results.compactMap(\.output)
        let failures = results.filter { !$0.succeeded }
        prefs.addRecent(outputs)
        updateStatusItem()
        let anchor = panel.frame.insetBy(dx: DropWidgetPanel.margin, dy: DropWidgetPanel.margin)

        if failures.isEmpty {
            widget.setState(.complete)
            if prefs.playSound { NSSound(named: "Glass")?.play() }
            let targets = Set(jobs.map { $0.target.fileExtension.uppercased() })
            let what = outputs.count == 1 ? "1 file" : "\(outputs.count) files"
            let message = targets.count == 1 ? "Converted \(what) → \(targets.first!)" : "Converted \(what)"
            toast.show(ToastContent(kind: .success, message: message, actionTitle: "Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(outputs)
            }, near: anchor, duration: 3.5)
            scheduleReset(after: 3.5)
        } else if failures.allSatisfy({ $0.error == "Cancelled" }) {
            widget.setState(.idle)
            if !outputs.isEmpty {
                toast.show(ToastContent(kind: .success, message: "Cancelled · \(outputs.count) converted", actionTitle: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(outputs)
                }, near: anchor, duration: 3.5)
            }
        } else {
            widget.setState(.error)
            if prefs.playSound { NSSound(named: "Basso")?.play() }
            let message = failures.count == 1 ? "1 file failed" : "\(failures.count) files failed"
            toast.show(ToastContent(kind: .failure, message: message, actionTitle: "View Details") { [weak self] in
                self?.showErrorDetails()
            }, near: anchor, duration: 6)
            // Error state stays until the user clicks the widget or starts another drop.
        }
    }

    private func scheduleReset(after seconds: Double) {
        resetTask?.cancel()
        resetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            switch self.widget.state {
            case .complete, .dragUnsupported: self.widget.setState(.idle)
            default: break
            }
        }
    }

    private func showProgressPopover() {
        progressModel.onCancel = { [weak self] in self?.cancelConversion() }
        showPopover(ProgressPopoverView(model: progressModel))
    }

    private func showErrorDetails() {
        toast.hide()
        guard let run = lastRun else { widget.setState(.idle); return }
        let failures = run.results.filter { !$0.succeeded }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = failures.count == 1 ? "1 file couldn't be converted" : "\(failures.count) files couldn't be converted"
        alert.informativeText = failures.prefix(12).map { "• \($0.input.lastPathComponent): \($0.error ?? "Unknown error")" }.joined(separator: "\n")
            + (failures.count > 12 ? "\n…and \(failures.count - 12) more" : "")
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Close")
        let succeeded = run.results.compactMap(\.output)
        if !succeeded.isEmpty { alert.addButton(withTitle: "Show Converted") }
        NSApp.activate()
        let response = alert.runModal()
        widget.setState(.idle)
        switch response {
        case .alertFirstButtonReturn:
            let failed = Set(failures.map(\.input))
            let retry = run.jobs.compactMap { job -> ConversionJob? in
                if job.target.isBatchMerge { return failed.contains(job.files[0].url) ? job : nil }
                let files = job.files.filter { failed.contains($0.url) }
                return files.isEmpty ? nil : ConversionJob(files: files, target: job.target)
            }
            start(retry, options: run.options)
        case .alertThirdButtonReturn:
            NSWorkspace.shared.activateFileViewerSelecting(succeeded)
        default: break
        }
    }

    // MARK: - Menu bar

    private func updateStatusItem() {
        guard prefs.showMenuBarIcon else {
            if let s = statusItem { NSStatusBar.system.removeStatusItem(s); statusItem = nil }
            return
        }
        if statusItem == nil {
            let s = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            s.button?.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "DropConvert")
            let menu = NSMenu()
            menu.delegate = self
            s.menu = menu
            statusItem = s
        }
    }

    /// Rebuilt each time it opens so Recent and the toggle title are current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let recentItem = NSMenuItem(title: "Recent Conversions", action: nil, keyEquivalent: "")
        let recentMenu = NSMenu()
        if prefs.recent.isEmpty {
            recentMenu.addItem(withTitle: "None Yet", action: nil, keyEquivalent: "").isEnabled = false
        } else {
            for url in prefs.recent {
                let item = NSMenuItem(title: url.lastPathComponent, action: #selector(revealRecent(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = url
                item.image = NSWorkspace.shared.icon(forFile: url.path)
                item.image?.size = NSSize(width: 16, height: 16)
                recentMenu.addItem(item)
            }
        }
        recentItem.submenu = recentMenu
        menu.addItem(recentItem)
        menu.addItem(withTitle: "Quick Convert…", action: #selector(quickConvert), keyEquivalent: "o").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: prefs.showWidget ? "Hide Desktop Widget" : "Show Desktop Widget", action: #selector(toggleWidget), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit DropConvert", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func revealRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc func quickConvert() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose files to convert"
        panel.prompt = "Choose"
        NSApp.activate()
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        handle(urls: panel.urls, instant: false)
    }

    @objc private func toggleWidget() { prefs.showWidget.toggle() }

    @objc private func toggleFloating() { prefs.widgetLevel = prefs.widgetLevel == .floating ? .desktop : .floating }

    @objc func openSettings() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(prefs: prefs))
            let w = NSWindow(contentViewController: host)
            w.title = "DropConvert Settings"
            w.styleMask = [.titled, .closable]
            w.setContentSize(NSSize(width: 520, height: 420))
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
