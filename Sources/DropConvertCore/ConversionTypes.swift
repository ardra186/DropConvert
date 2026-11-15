import Foundation
import UniformTypeIdentifiers

/// Broad grouping used by the popover and per-category defaults.
public enum FileCategory: String, CaseIterable, Sendable, Codable, Identifiable {
    case image, audio, video, document, data

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .image: "Image"
        case .audio: "Audio"
        case .video: "Video"
        case .document: "Document"
        case .data: "Data"
        }
    }

    public func pluralized(_ count: Int) -> String {
        count == 1 ? "1 \(displayName)" : "\(count) \(displayName)s"
    }
}

/// A target output format.
public enum ConversionTarget: String, CaseIterable, Sendable, Codable, Identifiable, Hashable {
    // Images
    case png, jpg, webp, heic, tiff
    case pdf           // single image → PDF, or text document → PDF
    case pdfMerged     // all dropped images → one PDF
    // Audio
    case m4a, wav, aiff, mp3, flac
    // Video
    case mp4, mp4hevc, mov, gif
    // Documents
    case txt, html, rtf, md
    // Data
    case json, jsonMinified, csv, tsv, yaml, plist

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .png: "PNG"
        case .jpg: "JPG"
        case .webp: "WEBP"
        case .heic: "HEIC"
        case .tiff: "TIFF"
        case .pdf: "PDF"
        case .pdfMerged: "PDF (merged)"
        case .m4a: "M4A"
        case .wav: "WAV"
        case .aiff: "AIFF"
        case .mp3: "MP3"
        case .flac: "FLAC"
        case .mp4: "MP4"
        case .mp4hevc: "MP4 (HEVC)"
        case .mov: "MOV"
        case .gif: "GIF"
        case .txt: "TXT"
        case .html: "HTML"
        case .rtf: "RTF"
        case .md: "MD"
        case .json: "JSON"
        case .jsonMinified: "JSON (min)"
        case .csv: "CSV"
        case .tsv: "TSV"
        case .yaml: "YAML"
        case .plist: "PLIST"
        }
    }

    public var fileExtension: String {
        switch self {
        case .pdfMerged: "pdf"
        case .mp4hevc: "mp4"
        case .jsonMinified: "json"
        default: rawValue
        }
    }

    /// Merged targets consume the whole batch and produce one output.
    public var isBatchMerge: Bool { self == .pdfMerged }
}

public enum QualityPreset: String, CaseIterable, Sendable, Codable {
    case high, balanced, compact
    public var label: String { rawValue.capitalized }
}

public enum ScaleOption: Sendable, Codable, Hashable {
    case percent(Int)      // 100, 75, 50
    case maxPixels(Int)    // longest side

    public static let presets: [ScaleOption] = [.percent(100), .percent(75), .percent(50)]

    public var label: String {
        switch self {
        case .percent(let p): "\(p)%"
        case .maxPixels(let px): "\(px) px"
        }
    }
}

public enum PageSize: String, CaseIterable, Sendable, Codable {
    case a4, letter
    public var label: String { self == .a4 ? "A4" : "Letter" }
    /// Size in PostScript points.
    public var points: CGSize {
        self == .a4 ? CGSize(width: 595.28, height: 841.89) : CGSize(width: 612, height: 792)
    }
}

public enum VideoResolution: String, CaseIterable, Sendable, Codable {
    case original, p1080, p720
    public var label: String {
        switch self {
        case .original: "Original"
        case .p1080: "1080p"
        case .p720: "720p"
        }
    }
}

/// All user-tunable options. Converters read the fields relevant to them.
public struct ConversionOptions: Sendable, Codable, Equatable {
    // Image
    public var quality: Double = 0.85           // 0.1 ... 1.0
    public var scale: ScaleOption = .percent(100)
    public var stripMetadata: Bool = false
    // Audio
    public var audioBitrate: Int = 192_000
    public var sampleRate: Double = 44_100
    public var mono: Bool = false
    // Video
    public var resolution: VideoResolution = .original
    public var videoQuality: QualityPreset = .balanced
    public var muteAudio: Bool = false
    // Documents
    public var pageDPI: Int = 150
    public var pageRange: ClosedRange<Int>? = nil  // 1-based, nil = all
    public var pageSize: PageSize = .a4
    // Data
    public var prettyPrint: Bool = true
    // Output
    public var outputDirectory: URL? = nil      // nil = same folder as input
    public var overwrite: Bool = false
    public var ffmpegPath: String? = nil        // custom binary path, if any
    public var pandocPath: String? = nil

    public init() {}
}

public enum ConversionError: LocalizedError, Sendable {
    case unsupportedInput(String)
    case unsupportedTarget(input: String, target: String)
    case readFailed(String)
    case writeFailed(String)
    case toolMissing(String)
    case toolFailed(tool: String, message: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unsupportedInput(let t): "Unsupported input type: \(t)"
        case .unsupportedTarget(let i, let t): "Can't convert \(i) to \(t)"
        case .readFailed(let m): "Couldn't read file: \(m)"
        case .writeFailed(let m): "Couldn't write output: \(m)"
        case .toolMissing(let t): "\(t) is required for this conversion but wasn't found. Set its path in Settings → Tools."
        case .toolFailed(let t, let m): "\(t) failed: \(m)"
        case .cancelled: "Cancelled"
        }
    }
}

public typealias ProgressHandler = @Sendable (Double) -> Void

public protocol FormatConverter: Sendable {
    var supportedInputs: [UTType] { get }
    func supportedOutputs(for input: UTType) -> [ConversionTarget]
    func convert(
        inputURL: URL,
        target: ConversionTarget,
        options: ConversionOptions,
        progress: @escaping ProgressHandler
    ) async throws -> URL
}

extension FormatConverter {
    public func accepts(_ type: UTType) -> Bool {
        supportedInputs.contains { type.conforms(to: $0) }
    }
}
