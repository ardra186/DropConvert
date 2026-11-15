import Foundation
import UniformTypeIdentifiers

public enum OutputNaming {
    /// `<original_name>.<new_ext>` in the output directory, appending ` (1)`, ` (2)`…
    /// on conflict unless `overwrite` is set. Never returns the input URL itself.
    public static func outputURL(
        for input: URL,
        extension ext: String,
        options: ConversionOptions,
        suffix: String = ""
    ) -> URL {
        let dir = options.outputDirectory ?? input.deletingLastPathComponent()
        let base = input.deletingPathExtension().lastPathComponent + suffix
        return uniqueURL(directory: dir, base: base, ext: ext, overwrite: options.overwrite, avoiding: input)
    }

    public static func uniqueURL(directory: URL, base: String, ext: String, overwrite: Bool, avoiding input: URL? = nil) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent(base).appendingPathExtension(ext)
        let isInput = { (url: URL) in input.map { $0.standardizedFileURL == url.standardizedFileURL } ?? false }
        if overwrite && !isInput(candidate) { return candidate }
        var n = 1
        while fm.fileExists(atPath: candidate.path) || isInput(candidate) {
            candidate = directory.appendingPathComponent("\(base) (\(n))").appendingPathExtension(ext)
            n += 1
        }
        return candidate
    }

    /// Removes an existing file at `url` (used when overwrite is on).
    static func prepare(_ url: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
    }
}

extension UTType {
    public static func of(_ url: URL) -> UTType? {
        if let t = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType { return t }
        return UTType(filenameExtension: url.pathExtension.lowercased())
    }

    // Types not always declared by the system.
    public static let webPImage = UTType("org.webmproject.webp") ?? UTType(filenameExtension: "webp") ?? .image
    public static let yamlText = UTType("public.yaml") ?? UTType(filenameExtension: "yaml", conformingTo: .text) ?? .text
    public static let markdownText = UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md", conformingTo: .text) ?? .text
    public static let tsvText = UTType("public.tab-separated-values-text") ?? UTType(filenameExtension: "tsv", conformingTo: .text) ?? .text
    public static let flacAudio = UTType("org.xiph.flac") ?? UTType(filenameExtension: "flac") ?? .audio
    public static let oggAudio = UTType(filenameExtension: "ogg") ?? .audio
    public static let mkvVideo = UTType(filenameExtension: "mkv") ?? .movie
    public static let webmVideo = UTType(filenameExtension: "webm") ?? .movie
}
