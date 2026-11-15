import DropConvertCore
import SwiftUI

@MainActor
final class PopoverModel: ObservableObject {
    let analysis: DropAnalysis
    @Published var selection: [FileCategory: ConversionTarget]
    @Published var options: ConversionOptions
    @Published var collapsed: Set<FileCategory> = []
    let outputLabel: String
    let instantOnClick: Bool
    var onConvert: (([ConversionJob], ConversionOptions) -> Void)?
    var onDismiss: (() -> Void)?

    init(analysis: DropAnalysis, prefs: Preferences) {
        self.analysis = analysis
        options = prefs.options
        instantOnClick = prefs.instantConvertOnClick
        outputLabel = prefs.outputMode == .custom ? (prefs.customOutputPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Custom") : "Same Folder"
        var sel: [FileCategory: ConversionTarget] = [:]
        for g in analysis.groups {
            let preferred = prefs.defaultTargets[g.category]
            sel[g.category] = preferred.flatMap { g.targets.contains($0) ? $0 : nil } ?? g.targets[0]
        }
        selection = sel
    }

    var isMixed: Bool { analysis.groups.count > 1 }

    var jobs: [ConversionJob] {
        analysis.groups.compactMap { g in selection[g.category].map { ConversionJob(files: g.files, target: $0) } }
    }

    var ctaTitle: String {
        if isMixed { return "Convert All (\(analysis.fileCount))" }
        guard let g = analysis.groups.first, let t = selection[g.category] else { return "Convert" }
        return "Convert to \(t.label)"
    }

    var header: String {
        if isMixed { return "\(analysis.fileCount) Files" }
        guard let g = analysis.groups.first else { return "" }
        let base = g.category.pluralized(g.files.count)
        return g.commonTypeLabel.map { "\(base) · \($0)" } ?? base
    }

    var subtitle: String {
        let bytes = analysis.groups.reduce(Int64(0)) { $0 + $1.totalBytes }
        var s = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + " total"
        if !analysis.unsupported.isEmpty { s += " · \(analysis.unsupported.count) skipped" }
        return s
    }

    func select(_ t: ConversionTarget, in c: FileCategory) {
        selection[c] = t
        if instantOnClick && !isMixed { convert() }
    }

    /// Number-key shortcut: applies to the single group, or the first expanded group in a mixed batch.
    func selectIndex(_ i: Int) {
        guard let g = analysis.groups.first(where: { !collapsed.contains($0.category) }) ?? analysis.groups.first,
              i < g.targets.count else { return }
        select(g.targets[i], in: g.category)
    }

    func convert() { onConvert?(jobs, options) }
}

struct FormatPopoverView: View {
    @ObservedObject var model: PopoverModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.header).font(.headline)
                Text(model.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.analysis.groups) { group in
                        GroupSection(model: model, group: group, showNumbers: group.id == model.analysis.groups.first?.id)
                    }
                }
            }
            .frame(maxHeight: 250)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            HStack {
                Label(model.outputLabel, systemImage: "folder").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(model.ctaTitle) { model.convert() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
            }
        }
        .padding(14)
        .frame(width: 300)
        .frame(maxHeight: 380)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(characters: .decimalDigits) { press in
            guard let n = Int(press.characters), (1...6).contains(n) else { return .ignored }
            model.selectIndex(n - 1)
            return .handled
        }
        .onExitCommand { model.onDismiss?() }
    }
}

private struct GroupSection: View {
    @ObservedObject var model: PopoverModel
    let group: BatchGroup
    let showNumbers: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.isMixed {
                Button {
                    if model.collapsed.contains(group.category) { model.collapsed.remove(group.category) } else { model.collapsed.insert(group.category) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: model.collapsed.contains(group.category) ? "chevron.right" : "chevron.down")
                            .font(.caption2.weight(.bold)).frame(width: 10)
                        Text(group.category.pluralized(group.files.count)).font(.subheadline.weight(.semibold))
                        Spacer()
                        if let t = model.selection[group.category] {
                            Text("→ \(t.label)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !model.collapsed.contains(group.category) {
                PillGrid(targets: group.targets, selected: model.selection[group.category], showNumbers: showNumbers) {
                    model.select($0, in: group.category)
                }
                OptionsBar(category: group.category, group: group, target: model.selection[group.category], options: $model.options)
            }
        }
    }
}

private struct PillGrid: View {
    let targets: [ConversionTarget]
    let selected: ConversionTarget?
    let showNumbers: Bool
    let onSelect: (ConversionTarget) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(Array(targets.enumerated()), id: \.element) { i, t in
                Button { onSelect(t) } label: {
                    HStack(spacing: 3) {
                        if showNumbers && i < 6 { Text("\(i + 1)").font(.caption2.monospacedDigit()).opacity(0.55) }
                        Text(t.label).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .background(Capsule().fill(selected == t ? Color.accentColor : Color.primary.opacity(0.08)))
                    .foregroundStyle(selected == t ? Color.white : Color.primary)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Convert to \(t.label)")
                .accessibilityAddTraits(selected == t ? .isSelected : [])
            }
        }
    }
}

private struct OptionsBar: View {
    let category: FileCategory
    let group: BatchGroup
    let target: ConversionTarget?
    @Binding var options: ConversionOptions

    var body: some View {
        HStack(spacing: 8) {
            switch category {
            case .image:
                if target.map({ [.jpg, .heic, .webp].contains($0) }) ?? false {
                    Menu(qualityLabel) {
                        ForEach([("High", 0.95), ("Balanced", 0.85), ("Compact", 0.7), ("Small", 0.5)], id: \.0) { name, q in
                            Button("\(name) \(Int(q * 100))%") { options.quality = q }
                        }
                    }
                }
                Menu("Scale \(options.scale.label)") {
                    ForEach(ScaleOption.presets, id: \.self) { s in Button(s.label) { options.scale = s } }
                    Divider()
                    ForEach([4096, 2048, 1080], id: \.self) { px in Button("Max \(px) px") { options.scale = .maxPixels(px) } }
                }
                Toggle("Strip EXIF", isOn: $options.stripMetadata).toggleStyle(.checkbox)
            case .audio:
                if target == .m4a || target == .mp3 {
                    Menu("\(options.audioBitrate / 1000)k") {
                        ForEach([128_000, 192_000, 320_000], id: \.self) { b in Button("\(b / 1000)k") { options.audioBitrate = b } }
                    }
                }
                Menu(options.sampleRate == 48_000 ? "48 kHz" : "44.1 kHz") {
                    Button("44.1 kHz") { options.sampleRate = 44_100 }
                    Button("48 kHz") { options.sampleRate = 48_000 }
                }
                Toggle("Mono", isOn: $options.mono).toggleStyle(.checkbox)
            case .video:
                if target == .m4a || target == .mp3 {
                    Menu("\(options.audioBitrate / 1000)k") {
                        ForEach([128_000, 192_000, 320_000], id: \.self) { b in Button("\(b / 1000)k") { options.audioBitrate = b } }
                    }
                } else {
                    Menu(options.resolution.label) {
                        ForEach(VideoResolution.allCases, id: \.self) { r in Button(r.label) { options.resolution = r } }
                    }
                    if target != .gif {
                        Menu(options.videoQuality.label) {
                            ForEach(QualityPreset.allCases, id: \.self) { q in Button(q.label) { options.videoQuality = q } }
                        }
                        Toggle("Mute", isOn: $options.muteAudio).toggleStyle(.checkbox)
                    }
                }
            case .document:
                if group.files.allSatisfy({ $0.type.conforms(to: .pdf) }) {
                    if target != .txt {
                        Menu("\(options.pageDPI) DPI") {
                            ForEach([72, 150, 300], id: \.self) { dpi in Button("\(dpi) DPI") { options.pageDPI = dpi } }
                        }
                    }
                } else if target == .pdf {
                    Menu(options.pageSize.label) {
                        ForEach(PageSize.allCases, id: \.self) { p in Button(p.label) { options.pageSize = p } }
                    }
                }
            case .data:
                if target == .json {
                    Toggle("Pretty-print", isOn: $options.prettyPrint).toggleStyle(.checkbox)
                }
            }
            Spacer(minLength: 0)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .font(.caption)
        .controlSize(.small)
    }

    private var qualityLabel: String {
        let q = Int((options.quality * 100).rounded())
        let name = q >= 95 ? "High" : q >= 85 ? "Balanced" : q >= 70 ? "Compact" : "Small"
        return "\(name) \(q)%"
    }
}

// MARK: - Mini progress popover (click widget while converting)

@MainActor
final class ProgressModel: ObservableObject {
    @Published var fraction: Double = 0
    @Published var completed = 0
    @Published var total = 0
    @Published var title = ""
    var onCancel: (() -> Void)?
}

struct ProgressPopoverView: View {
    @ObservedObject var model: ProgressModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.title).font(.headline)
            ProgressView(value: model.fraction)
            HStack {
                Text("\(model.completed) of \(model.total) done · \(Int(model.fraction * 100))%")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { model.onCancel?() }.controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 260)
    }
}
