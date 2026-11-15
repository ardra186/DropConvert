import AppKit
import DropConvertCore
import Foundation
import ServiceManagement

enum WidgetLevel: String, CaseIterable {
    case desktop, floating
    var label: String { self == .desktop ? "Desktop (below windows)" : "Floating (always on top)" }
}

enum OutputMode: String, CaseIterable {
    case sameFolder, custom
    var label: String { self == .sameFolder ? "Same Folder" : "Custom Folder" }
}

/// All persisted settings. Backed by UserDefaults; observed by SwiftUI views.
@MainActor
final class Preferences: ObservableObject {
    static let shared = Preferences()
    private let d = UserDefaults.standard

    private func load<T>(_ key: String, _ fallback: T) -> T { (d.object(forKey: key) as? T) ?? fallback }

    // General
    @Published var widgetLevel: WidgetLevel { didSet { d.set(widgetLevel.rawValue, forKey: "widgetLevel"); onChange?() } }
    @Published var showWidget: Bool { didSet { d.set(showWidget, forKey: "showWidget"); onChange?() } }
    @Published var showMenuBarIcon: Bool { didSet { d.set(showMenuBarIcon, forKey: "showMenuBarIcon"); onChange?() } }
    @Published var snapToEdges: Bool { didSet { d.set(snapToEdges, forKey: "snapToEdges") } }
    @Published var playSound: Bool { didSet { d.set(playSound, forKey: "playSound") } }
    @Published var instantConvertOnClick: Bool { didSet { d.set(instantConvertOnClick, forKey: "instantConvertOnClick") } }
    @Published var launchAtLogin: Bool {
        didSet {
            d.set(launchAtLogin, forKey: "launchAtLogin")
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("DropConvert: launch-at-login change failed: \(error.localizedDescription)")
            }
        }
    }

    // Formats & presets
    @Published var defaultTargets: [FileCategory: ConversionTarget] {
        didSet { d.set(Dictionary(uniqueKeysWithValues: defaultTargets.map { ($0.key.rawValue, $0.value.rawValue) }), forKey: "defaultTargets") }
    }
    @Published var options: ConversionOptions {
        didSet { if let data = try? JSONEncoder().encode(options) { d.set(data, forKey: "options") } }
    }

    // Output
    @Published var outputMode: OutputMode { didSet { d.set(outputMode.rawValue, forKey: "outputMode") } }
    @Published var customOutputPath: String? { didSet { d.set(customOutputPath, forKey: "customOutputPath") } }
    @Published var overwrite: Bool { didSet { d.set(overwrite, forKey: "overwrite") } }

    // Tools
    @Published var ffmpegPath: String { didSet { d.set(ffmpegPath, forKey: "ffmpegPath"); onChange?() } }
    @Published var pandocPath: String { didSet { d.set(pandocPath, forKey: "pandocPath") } }

    /// Called when a setting that affects the widget/menu bar/engine changes.
    var onChange: (() -> Void)?

    static let fallbackTargets: [FileCategory: ConversionTarget] = [.image: .jpg, .audio: .m4a, .video: .mp4, .document: .pdf, .data: .json]

    private init() {
        widgetLevel = WidgetLevel(rawValue: d.string(forKey: "widgetLevel") ?? "") ?? .desktop
        showWidget = (d.object(forKey: "showWidget") as? Bool) ?? true
        showMenuBarIcon = (d.object(forKey: "showMenuBarIcon") as? Bool) ?? true
        snapToEdges = (d.object(forKey: "snapToEdges") as? Bool) ?? true
        playSound = (d.object(forKey: "playSound") as? Bool) ?? true
        instantConvertOnClick = (d.object(forKey: "instantConvertOnClick") as? Bool) ?? false
        launchAtLogin = SMAppService.mainApp.status == .enabled

        var targets = Self.fallbackTargets
        if let saved = d.dictionary(forKey: "defaultTargets") as? [String: String] {
            for (k, v) in saved { if let c = FileCategory(rawValue: k), let t = ConversionTarget(rawValue: v) { targets[c] = t } }
        }
        defaultTargets = targets
        options = d.data(forKey: "options").flatMap { try? JSONDecoder().decode(ConversionOptions.self, from: $0) } ?? ConversionOptions()

        outputMode = OutputMode(rawValue: d.string(forKey: "outputMode") ?? "") ?? .sameFolder
        customOutputPath = d.string(forKey: "customOutputPath")
        overwrite = d.bool(forKey: "overwrite")
        ffmpegPath = d.string(forKey: "ffmpegPath") ?? ""
        pandocPath = d.string(forKey: "pandocPath") ?? ""
    }

    var resolvedFFmpeg: String? { ExternalTools.locate("ffmpeg", custom: ffmpegPath) }
    var resolvedPandoc: String? { ExternalTools.locate("pandoc", custom: pandocPath) }

    /// Options with output/tool settings folded in, ready to hand to the engine.
    func effectiveOptions(_ base: ConversionOptions? = nil) -> ConversionOptions {
        var o = base ?? options
        o.outputDirectory = outputMode == .custom ? customOutputPath.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
        o.overwrite = overwrite
        o.ffmpegPath = ffmpegPath.isEmpty ? nil : ffmpegPath
        o.pandocPath = pandocPath.isEmpty ? nil : pandocPath
        return o
    }

    // MARK: Widget position, keyed by screen resolution

    private func positionKey(for screen: NSScreen) -> String {
        "widgetOrigin-\(Int(screen.frame.width))x\(Int(screen.frame.height))"
    }

    func widgetOrigin(for screen: NSScreen) -> CGPoint? {
        guard let s = d.string(forKey: positionKey(for: screen)) else { return nil }
        let p = NSPointFromString(s)
        return p == .zero ? nil : p
    }

    func saveWidgetOrigin(_ p: CGPoint, screen: NSScreen) {
        d.set(NSStringFromPoint(p), forKey: positionKey(for: screen))
    }

    // MARK: Recent conversions

    @Published private(set) var recent: [URL] = []

    func addRecent(_ urls: [URL]) {
        recent = Array((urls + recent.filter { !urls.contains($0) }).prefix(10))
    }
}
