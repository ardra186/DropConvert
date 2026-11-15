import AppKit
import CoreText
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// PDF → images/text, and TXT/MD/RTF/HTML ↔ PDF/HTML/RTF/TXT/MD.
public struct DocumentConverter: FormatConverter {
    public init() {}

    public var supportedInputs: [UTType] { [.pdf, .rtf, .html, .markdownText, .plainText] }

    public func supportedOutputs(for input: UTType) -> [ConversionTarget] {
        if input.conforms(to: .pdf) { return [.png, .jpg, .txt] }
        var targets: [ConversionTarget] = [.pdf, .html, .rtf, .txt, .md]
        if input.conforms(to: .html) { targets.removeAll { $0 == .html } }
        else if input.conforms(to: .rtf) { targets.removeAll { $0 == .rtf } }
        else if input.conforms(to: .markdownText) { targets.removeAll { $0 == .md } }
        else if input.conforms(to: .plainText) { targets.removeAll { $0 == .txt } }
        return targets
    }

    public func convert(inputURL: URL, target: ConversionTarget, options: ConversionOptions, progress: @escaping ProgressHandler) async throws -> URL {
        let type = UTType.of(inputURL) ?? .data
        progress(0.05)
        let out: URL
        if type.conforms(to: .pdf) {
            out = try await convertPDF(inputURL, target: target, options: options, progress: progress)
        } else {
            out = try await convertText(inputURL, type: type, target: target, options: options)
        }
        progress(1)
        return out
    }

    // MARK: - PDF input

    func convertPDF(_ url: URL, target: ConversionTarget, options: ConversionOptions, progress: @escaping ProgressHandler) async throws -> URL {
        guard let doc = PDFDocument(url: url) else { throw ConversionError.readFailed(url.lastPathComponent) }
        if doc.isLocked { throw ConversionError.readFailed("PDF is password-protected") }

        if target == .txt {
            let out = OutputNaming.outputURL(for: url, extension: "txt", options: options)
            try write(Data((doc.string ?? "").utf8), to: out)
            return out
        }
        guard target == .png || target == .jpg else { throw ConversionError.unsupportedTarget(input: "PDF", target: target.label) }

        let total = doc.pageCount
        let range = options.pageRange.map { max($0.lowerBound, 1)...min($0.upperBound, total) } ?? 1...max(total, 1)
        guard total > 0, !range.isEmpty else { throw ConversionError.readFailed("No pages in range") }
        let pages = Array(range)

        // One page → single file. Several pages → "<name> pages/" folder.
        let single = pages.count == 1
        let folder: URL
        if single {
            folder = options.outputDirectory ?? url.deletingLastPathComponent()
        } else {
            let base = options.outputDirectory ?? url.deletingLastPathComponent()
            folder = OutputNaming.uniqueURL(directory: base, base: url.deletingPathExtension().lastPathComponent + " pages", ext: "", overwrite: false)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let digits = String(total).count
        var firstOut: URL?
        for (n, pageNumber) in pages.enumerated() {
            try Task.checkCancellation()
            guard let page = doc.page(at: pageNumber - 1) else { continue }
            let image = try render(page: page, dpi: options.pageDPI)
            let out: URL
            if single {
                out = OutputNaming.outputURL(for: url, extension: target.fileExtension, options: options)
            } else {
                let name = "page-" + String(repeating: "0", count: max(digits - String(pageNumber).count, 0)) + "\(pageNumber)"
                out = folder.appendingPathComponent(name).appendingPathExtension(target.fileExtension)
            }
            try writeImage(image, to: out, target: target, quality: options.quality)
            firstOut = firstOut ?? out
            progress(Double(n + 1) / Double(pages.count) * 0.95)
        }
        return single ? (firstOut ?? folder) : folder
    }

    func render(page: PDFPage, dpi: Int) throws -> CGImage {
        let box = page.bounds(for: .mediaBox)
        let scale = CGFloat(dpi) / 72
        // Respect page rotation.
        let rotated = page.rotation % 180 != 0
        let w = Int((rotated ? box.height : box.width) * scale), h = Int((rotated ? box.width : box.height) * scale)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ConversionError.writeFailed("Couldn't allocate page bitmap")
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        guard let img = ctx.makeImage() else { throw ConversionError.writeFailed("Couldn't render page") }
        return img
    }

    func writeImage(_ image: CGImage, to url: URL, target: ConversionTarget, quality: Double) throws {
        let type: UTType = target == .jpg ? .jpeg : .png
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw ConversionError.writeFailed(url.lastPathComponent)
        }
        let props: [CFString: Any] = target == .jpg ? [kCGImageDestinationLossyCompressionQuality: quality] : [:]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ConversionError.writeFailed(url.lastPathComponent) }
    }

    // MARK: - Text documents

    func convertText(_ url: URL, type: UTType, target: ConversionTarget, options: ConversionOptions) async throws -> URL {
        let out = OutputNaming.outputURL(for: url, extension: target.fileExtension, options: options)
        if options.overwrite { try OutputNaming.prepare(out) }

        // Prefer pandoc when available for anything involving Markdown.
        let involvesMarkdown = type.conforms(to: .markdownText) || target == .md
        if involvesMarkdown, target != .pdf, let pandoc = ExternalTools.locate("pandoc", custom: options.pandocPath) {
            try await runPandoc(pandoc, input: url, inputType: type, output: out, target: target)
            return out
        }
        if target == .md {
            // Without pandoc, emit the plain-text content as Markdown (lossless for TXT).
            let attributed = try await Self.loadAttributed(url, type: type)
            try write(Data(attributed.string.utf8), to: out)
            return out
        }

        let attributed = try await Self.loadAttributed(url, type: type)
        try Task.checkCancellation()
        switch target {
        case .txt:
            try write(Data(attributed.string.utf8), to: out)
        case .rtf, .html:
            let docType: NSAttributedString.DocumentType = target == .rtf ? .rtf : .html
            let boxed = UncheckedBox(attributed)
            let data: Data = try await MainActor.run {
                let attributed = boxed.value
                return try attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: docType])
            }
            try write(data, to: out)
        case .pdf:
            try Self.renderPDF(attributed, pageSize: options.pageSize.points, to: out)
        default:
            throw ConversionError.unsupportedTarget(input: url.pathExtension, target: target.label)
        }
        return out
    }

    static func loadAttributed(_ url: URL, type: UTType) async throws -> NSAttributedString {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw ConversionError.readFailed(error.localizedDescription) }
        let body = NSFont.systemFont(ofSize: 12)

        if type.conforms(to: .markdownText) {
            let text = String(decoding: data, as: UTF8.self)
            let parsed = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
            let ns = NSMutableAttributedString(parsed)
            // Inline markdown carries presentation intents only; give it a body font + bold/italic traits.
            ns.enumerateAttributes(in: NSRange(location: 0, length: ns.length)) { attrs, range, _ in
                var font = body
                if let intent = attrs[NSAttributedString.Key("NSInlinePresentationIntent")] as? NSNumber {
                    let v = InlinePresentationIntent(rawValue: intent.uintValue)
                    var traits: NSFontDescriptor.SymbolicTraits = []
                    if v.contains(.stronglyEmphasized) { traits.insert(.bold) }
                    if v.contains(.emphasized) { traits.insert(.italic) }
                    if v.contains(.code) { font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular) }
                    if !traits.isEmpty { font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font }
                }
                ns.addAttribute(.font, value: font, range: range)
            }
            styleMarkdownHeadings(ns)
            return ns
        }
        if type.conforms(to: .rtf) || type.conforms(to: .html) {
            let docType: NSAttributedString.DocumentType = type.conforms(to: .rtf) ? .rtf : .html
            // HTML import uses WebKit and must run on the main thread.
            let box = try await MainActor.run {
                do {
                    return UncheckedBox(try NSAttributedString(data: data, options: [.documentType: docType, .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil))
                } catch { throw ConversionError.readFailed(error.localizedDescription) }
            }
            return box.value
        }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return NSAttributedString(string: text, attributes: [.font: body, .foregroundColor: NSColor.black])
    }

    /// Enlarges `#`-prefixed lines, since inline-only markdown parsing leaves them as text.
    static func styleMarkdownHeadings(_ ns: NSMutableAttributedString) {
        let s = ns.string as NSString
        var loc = 0
        var edits: [(NSRange, Int)] = []
        while loc < s.length {
            let lineRange = s.lineRange(for: NSRange(location: loc, length: 0))
            let line = s.substring(with: lineRange)
            if let m = line.range(of: #"^#{1,6} "#, options: .regularExpression) {
                edits.append((lineRange, line.distance(from: m.lowerBound, to: m.upperBound) - 1))
            }
            loc = NSMaxRange(lineRange)
        }
        for (range, level) in edits.reversed() {
            let size: CGFloat = [0, 22, 18, 15, 13, 12, 12][level]
            ns.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: size), range: range)
            ns.deleteCharacters(in: NSRange(location: range.location, length: level + 1))
        }
    }

    /// Paginates an attributed string into a PDF with 72pt margins.
    static func renderPDF(_ text: NSAttributedString, pageSize: CGSize, to url: URL) throws {
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else { throw ConversionError.writeFailed(url.lastPathComponent) }
        // Documents with no colour info would otherwise render with the (possibly dark-mode) label colour.
        let normalized = NSMutableAttributedString(attributedString: text)
        normalized.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: normalized.length)) { v, range, _ in
            if v == nil { normalized.addAttribute(.foregroundColor, value: NSColor.black, range: range) }
        }
        let framesetter = CTFramesetterCreateWithAttributedString(normalized)
        let frameRect = mediaBox.insetBy(dx: 72, dy: 72)
        var start = 0
        repeat {
            ctx.beginPDFPage(nil)
            let path = CGPath(rect: frameRect, transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: start, length: 0), path, nil)
            CTFrameDraw(frame, ctx)
            let visible = CTFrameGetVisibleStringRange(frame)
            ctx.endPDFPage()
            if visible.length == 0 { break }   // guard against an unfittable glyph
            start += visible.length
        } while start < normalized.length
        ctx.closePDF()
    }

    func runPandoc(_ pandoc: String, input: URL, inputType: UTType, output: URL, target: ConversionTarget) async throws {
        let from: String = inputType.conforms(to: .markdownText) ? "markdown" : inputType.conforms(to: .html) ? "html"
            : inputType.conforms(to: .rtf) ? "rtf" : "markdown"
        let to: String = switch target {
        case .html: "html"
        case .rtf: "rtf"
        case .md: "gfm"
        default: "plain"
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: pandoc)
        p.arguments = ["-f", from, "-t", to, "-s", input.path, "-o", output.path]
        let err = Pipe()
        p.standardError = err
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            p.terminationHandler = { _ in c.resume() }
            do { try p.run() } catch { p.terminationHandler = nil; c.resume(throwing: error) }
        }
        if p.terminationStatus != 0 {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw ConversionError.toolFailed(tool: "pandoc", message: msg)
        }
    }

    func write(_ data: Data, to url: URL) throws {
        do { try data.write(to: url, options: .atomic) } catch { throw ConversionError.writeFailed(error.localizedDescription) }
    }
}
