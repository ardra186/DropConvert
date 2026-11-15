import Foundation
import UniformTypeIdentifiers

public struct InputFile: Sendable, Hashable, Identifiable {
    public let url: URL
    public let type: UTType
    public let category: FileCategory
    public let size: Int64
    public var id: URL { url }
}

/// Files of one category from a drop, plus the targets valid for every file in the group.
public struct BatchGroup: Sendable, Identifiable {
    public let category: FileCategory
    public let files: [InputFile]
    public let targets: [ConversionTarget]
    public var id: FileCategory { category }

    /// e.g. "HEIC" when homogeneous, nil when mixed.
    public var commonTypeLabel: String? {
        let exts = Set(files.map { $0.url.pathExtension.uppercased() })
        return exts.count == 1 ? exts.first : nil
    }
    public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
}

public struct ConversionJob: Sendable {
    public let files: [InputFile]
    public let target: ConversionTarget
    public init(files: [InputFile], target: ConversionTarget) { self.files = files; self.target = target }
}

public struct ConversionResult: Sendable {
    public let input: URL
    public let output: URL?
    public let error: String?
    public var succeeded: Bool { output != nil }
}

public struct DropAnalysis: Sendable {
    public let groups: [BatchGroup]
    public let unsupported: [URL]
    public var fileCount: Int { groups.reduce(0) { $0 + $1.files.count } }
    public var isEmpty: Bool { groups.isEmpty }
}

public final class ConversionEngine: Sendable {
    public let image: ImageConverter
    public let media: MediaConverter
    public let data = DataConverter()
    public let document = DocumentConverter()

    public init(ffmpegPath: String?) {
        image = ImageConverter(ffmpegPath: ffmpegPath)
        media = MediaConverter(ffmpegPath: ffmpegPath)
    }

    /// Order matters: data formats (JSON/CSV/YAML/XML) also conform to public.text.
    var ordered: [any FormatConverter] { [image, media, data, document] }

    public func classify(_ url: URL) -> InputFile? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
              let type = UTType.of(url) else { return nil }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let category: FileCategory
        if image.accepts(type) { category = .image }
        else if media.accepts(type) { category = MediaConverter.isVideo(type) ? .video : .audio }
        else if data.accepts(type) { category = .data }
        else if document.accepts(type) { category = .document }
        else { return nil }
        return InputFile(url: url, type: type, category: category, size: size)
    }

    public func converter(for category: FileCategory) -> any FormatConverter {
        switch category {
        case .image: image
        case .audio, .video: media
        case .data: data
        case .document: document
        }
    }

    public func analyze(_ urls: [URL]) -> DropAnalysis {
        var byCategory: [FileCategory: [InputFile]] = [:]
        var unsupported: [URL] = []
        for url in urls {
            if let f = classify(url) { byCategory[f.category, default: []].append(f) } else { unsupported.append(url) }
        }
        let groups = FileCategory.allCases.compactMap { cat -> BatchGroup? in
            guard let files = byCategory[cat], !files.isEmpty else { return nil }
            let conv = converter(for: cat)
            var targets = conv.supportedOutputs(for: files[0].type)
            for f in files.dropFirst() {
                let allowed = Set(conv.supportedOutputs(for: f.type))
                targets.removeAll { !allowed.contains($0) }
            }
            if files.count == 1 { targets.removeAll { $0 == .pdfMerged } }
            return targets.isEmpty ? nil : BatchGroup(category: cat, files: files, targets: targets)
        }
        return DropAnalysis(groups: groups, unsupported: unsupported)
    }

    /// Runs jobs with bounded concurrency. `progress` receives overall fraction 0...1 and
    /// the number of finished units. Results are returned in input order.
    public func run(
        _ jobs: [ConversionJob],
        options: ConversionOptions,
        progress: @escaping @Sendable (_ fraction: Double, _ completed: Int, _ total: Int) -> Void
    ) async -> [ConversionResult] {
        // Flatten into units of work: one per file, or one per merge job.
        struct Unit: Sendable { let index: Int; let files: [InputFile]; let target: ConversionTarget; let category: FileCategory }
        var units: [Unit] = []
        for job in jobs {
            guard let cat = job.files.first?.category else { continue }
            if job.target.isBatchMerge {
                units.append(Unit(index: units.count, files: job.files, target: job.target, category: cat))
            } else {
                for f in job.files { units.append(Unit(index: units.count, files: [f], target: job.target, category: cat)) }
            }
        }
        let total = units.count
        guard total > 0 else { return [] }

        let tracker = ProgressTracker(count: total, report: progress)
        let heavy = units.contains { $0.category == .video || $0.category == .audio }
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let limit = max(1, heavy ? cores / 2 : cores)

        var results = [ConversionResult?](repeating: nil, count: total)
        await withTaskGroup(of: (Int, ConversionResult).self) { group in
            var next = 0
            func add() {
                let unit = units[next]
                next += 1
                group.addTask { [self] in
                    let onProgress: ProgressHandler = { tracker.update(unit.index, $0) }
                    do {
                        let out: URL
                        if unit.target.isBatchMerge {
                            out = try await image.convertMerged(inputs: unit.files.map(\.url), options: options, progress: onProgress)
                        } else {
                            out = try await converter(for: unit.category).convert(inputURL: unit.files[0].url, target: unit.target,
                                                                                  options: options, progress: onProgress)
                        }
                        tracker.finish(unit.index)
                        return (unit.index, ConversionResult(input: unit.files[0].url, output: out, error: nil))
                    } catch {
                        tracker.finish(unit.index)
                        let message = (error as? CancellationError) != nil ? "Cancelled" : error.localizedDescription
                        return (unit.index, ConversionResult(input: unit.files[0].url, output: nil, error: message))
                    }
                }
            }
            for _ in 0..<min(limit, total) { add() }
            while let (i, r) = await group.next() {
                results[i] = r
                if next < total && !Task.isCancelled { add() }
            }
        }
        return results.enumerated().map { i, r in
            r ?? ConversionResult(input: units[i].files[0].url, output: nil, error: "Cancelled")
        }
    }
}

final class ProgressTracker: @unchecked Sendable {
    private var fractions: [Double]
    private var done = 0
    private let lock = NSLock()
    private let report: @Sendable (Double, Int, Int) -> Void

    init(count: Int, report: @escaping @Sendable (Double, Int, Int) -> Void) {
        fractions = Array(repeating: 0, count: count)
        self.report = report
    }

    func update(_ i: Int, _ f: Double) {
        lock.lock()
        fractions[i] = max(fractions[i], min(f, 1))
        let (overall, d, n) = (fractions.reduce(0, +) / Double(fractions.count), done, fractions.count)
        lock.unlock()
        report(overall, d, n)
    }

    func finish(_ i: Int) {
        lock.lock()
        fractions[i] = 1
        done += 1
        let (overall, d, n) = (fractions.reduce(0, +) / Double(fractions.count), done, fractions.count)
        lock.unlock()
        report(overall, d, n)
    }
}
