import AppKit
import DropConvertCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var prefs: Preferences

    var body: some View {
        TabView {
            GeneralTab(prefs: prefs).tabItem { Label("General", systemImage: "gearshape") }
            FormatsTab(prefs: prefs).tabItem { Label("Formats & Presets", systemImage: "slider.horizontal.3") }
            OutputTab(prefs: prefs).tabItem { Label("Output", systemImage: "folder") }
            ToolsTab(prefs: prefs).tabItem { Label("Tools", systemImage: "wrench.and.screwdriver") }
        }
        .padding(16)
        .frame(width: 520, height: 420)
    }
}

private struct GeneralTab: View {
    @ObservedObject var prefs: Preferences

    var body: some View {
        Form {
            Picker("Widget level:", selection: $prefs.widgetLevel) {
                ForEach(WidgetLevel.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Toggle("Show desktop widget", isOn: $prefs.showWidget)
            Toggle("Snap widget to screen edges", isOn: $prefs.snapToEdges)
            Toggle("Show menu bar icon", isOn: $prefs.showMenuBarIcon)
            Divider()
            Toggle("Convert immediately when a format is clicked", isOn: $prefs.instantConvertOnClick)
            Toggle("Play sound on completion", isOn: $prefs.playSound)
            Toggle("Launch at login", isOn: $prefs.launchAtLogin)
            Text("Tip: hold ⌥ Option while dropping to skip the popover and use your default formats.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

private struct FormatsTab: View {
    @ObservedObject var prefs: Preferences

    private static let choices: [FileCategory: [ConversionTarget]] = [
        .image: [.jpg, .png, .webp, .heic, .tiff, .pdf],
        .audio: [.m4a, .wav, .aiff, .mp3, .flac],
        .video: [.mp4, .mp4hevc, .mov, .gif, .m4a],
        .document: [.pdf, .html, .rtf, .txt, .md],
        .data: [.json, .jsonMinified, .csv, .tsv, .yaml, .plist],
    ]

    private func binding(_ c: FileCategory) -> Binding<ConversionTarget> {
        Binding(get: { prefs.defaultTargets[c] ?? Preferences.fallbackTargets[c]! },
                set: { prefs.defaultTargets[c] = $0 })
    }

    var body: some View {
        Form {
            Section("Default target (⌥-drop and popover preselection)") {
                ForEach(FileCategory.allCases) { c in
                    Picker("\(c.displayName):", selection: binding(c)) {
                        ForEach(Self.choices[c]!, id: \.self) { Text($0.label).tag($0) }
                    }
                }
            }
            Section("Images") {
                HStack {
                    Text("Quality:")
                    Slider(value: $prefs.options.quality, in: 0.1...1.0, step: 0.05)
                    Text("\(Int(prefs.options.quality * 100))%").monospacedDigit().frame(width: 40)
                }
                Toggle("Strip EXIF / metadata", isOn: $prefs.options.stripMetadata)
            }
            Section("Audio & Video") {
                Picker("Bitrate:", selection: $prefs.options.audioBitrate) {
                    ForEach([128_000, 192_000, 320_000], id: \.self) { Text("\($0 / 1000)k").tag($0) }
                }
                Picker("Sample rate:", selection: $prefs.options.sampleRate) {
                    Text("44.1 kHz").tag(44_100.0)
                    Text("48 kHz").tag(48_000.0)
                }
                Picker("Video resolution:", selection: $prefs.options.resolution) {
                    ForEach(VideoResolution.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Video quality:", selection: $prefs.options.videoQuality) {
                    ForEach(QualityPreset.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            Section("Documents & Data") {
                Picker("PDF page size:", selection: $prefs.options.pageSize) {
                    ForEach(PageSize.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("PDF → image DPI:", selection: $prefs.options.pageDPI) {
                    ForEach([72, 150, 300], id: \.self) { Text("\($0)").tag($0) }
                }
                Toggle("Pretty-print JSON", isOn: $prefs.options.prettyPrint)
            }
        }
        .formStyle(.grouped)
    }
}

private struct OutputTab: View {
    @ObservedObject var prefs: Preferences

    var body: some View {
        Form {
            Picker("Save converted files to:", selection: $prefs.outputMode) {
                ForEach(OutputMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.radioGroup)
            if prefs.outputMode == .custom {
                HStack {
                    Text(prefs.customOutputPath ?? "No folder chosen")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose…") { chooseFolder() }
                }
            }
            Toggle("Overwrite existing files", isOn: $prefs.overwrite)
            Text(prefs.overwrite ? "Files with the same name are replaced." : "Name conflicts get “ (1)”, “ (2)”… appended.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        if panel.runModal() == .OK, let url = panel.url { prefs.customOutputPath = url.path }
    }
}

private struct ToolsTab: View {
    @ObservedObject var prefs: Preferences

    var body: some View {
        Form {
            Text("Optional command-line tools unlock extra formats. Leave the path empty to auto-detect Homebrew installs.")
                .font(.caption).foregroundStyle(.secondary)
            ToolRow(name: "ffmpeg", unlocks: "MKV, WEBM, AVI, OGG input · MP3 & FLAC output · WebP fallback",
                    path: $prefs.ffmpegPath, resolved: prefs.resolvedFFmpeg)
            ToolRow(name: "pandoc", unlocks: "Higher-fidelity Markdown ↔ HTML / RTF",
                    path: $prefs.pandocPath, resolved: prefs.resolvedPandoc)
        }
        .formStyle(.grouped)
    }
}

private struct ToolRow: View {
    let name: String
    let unlocks: String
    @Binding var path: String
    let resolved: String?

    var body: some View {
        Section(name) {
            HStack {
                TextField("Path", text: $path, prompt: Text("Auto-detect"))
                Button("Browse…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.treatsFilePackagesAsDirectories = true
                    panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
                    if panel.runModal() == .OK, let url = panel.url { path = url.path }
                }
            }
            HStack(spacing: 6) {
                Image(systemName: resolved == nil ? "xmark.circle" : "checkmark.circle.fill")
                    .foregroundStyle(resolved == nil ? Color.secondary : Color.green)
                Text(resolved.map { "Found at \($0)" } ?? "Not found — install with `brew install \(name)`")
                    .font(.caption)
            }
            Text("Unlocks: \(unlocks)").font(.caption).foregroundStyle(.secondary)
        }
    }
}
