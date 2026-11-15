import AppKit
import CoreImage
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public struct ImageConverter: FormatConverter {
    public enum WebPEncoder: Sendable, Equatable { case imageIO, ffmpeg(String), cwebp(String) }

    /// How WebP output is produced on this machine, or nil when no encoder exists.
    public let webpEncoder: WebPEncoder?

    public init(ffmpegPath: String? = nil) {
        if Self.canEncode(.webPImage) {
            webpEncoder = .imageIO
        } else if let ffmpeg = ffmpegPath, ExternalTools.ffmpegHasEncoder(ffmpeg, "libwebp") {
            webpEncoder = .ffmpeg(ffmpeg)
        } else if let cwebp = ExternalTools.locate("cwebp") {
            webpEncoder = .cwebp(cwebp)
        } else {
            webpEncoder = nil
        }
    }

    public var supportedInputs: [UTType] {
        [.heic, .heif, .png, .jpeg, .webPImage, .tiff, .bmp, .gif, .svg]
    }

    public func supportedOutputs(for input: UTType) -> [ConversionTarget] {
        let all: [ConversionTarget] = [.jpg, .png, .webp, .heic, .tiff, .pdf, .pdfMerged]
        return all.filter { target in
            // Don't offer the identity conversion for formats where it would be a no-op.
            switch target {
            case .jpg: !input.conforms(to: .jpeg)
            case .png: !input.conforms(to: .png)
            case .heic: !input.conforms(to: .heic)
            case .tiff: !input.conforms(to: .tiff)
            case .webp: webpEncoder != nil && !input.conforms(to: .webPImage)
            default: true
            }
        }
    }

    public func convert(inputURL: URL, target: ConversionTarget, options: ConversionOptions, progress: @escaping ProgressHandler) async throws -> URL {
        try Task.checkCancellation()
        progress(0.05)
        let out = OutputNaming.outputURL(for: inputURL, extension: target.fileExtension, options: options)
        if options.overwrite { try OutputNaming.prepare(out) }

        switch target {
        case .pdf:
            try Self.writePDF(from: [inputURL], to: out, options: options)
        case .webp where webpEncoder != .imageIO:
            guard let encoder = webpEncoder else { throw ConversionError.toolMissing("A WebP encoder (ffmpeg with libwebp, or cwebp)") }
            try await Self.writeWebPExternally(encoder, input: inputURL, output: out, options: options, progress: progress)
        case .png, .jpg, .webp, .heic, .tiff:
            try Self.writeRaster(input: inputURL, output: out, target: target, options: options)
        default:
            throw ConversionError.unsupportedTarget(input: inputURL.pathExtension, target: target.label)
        }
        progress(1)
        return out
    }

    /// Combines all images into one PDF named after the first input.
    public func convertMerged(inputs: [URL], options: ConversionOptions, progress: @escaping ProgressHandler) async throws -> URL {
        guard let first = inputs.first else { throw ConversionError.readFailed("No inputs") }
        let out = OutputNaming.outputURL(for: first, extension: "pdf", options: options, suffix: inputs.count > 1 ? " (merged)" : "")
        if options.overwrite { try OutputNaming.prepare(out) }
        try Self.writePDF(from: inputs, to: out, options: options, progress: progress)
        progress(1)
        return out
    }

    // MARK: - Raster

    static func utType(for target: ConversionTarget) -> UTType {
        switch target {
        case .png: .png
        case .jpg: .jpeg
        case .webp: .webPImage
        case .heic: .heic
        case .tiff: .tiff
        default: .png
        }
    }

    static func canEncode(_ type: UTType) -> Bool {
        let ids = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        return ids.contains(type.identifier)
    }

    /// Loads a display-oriented, optionally downscaled CGImage plus the source metadata.
    static func loadImage(_ url: URL, options: ConversionOptions) throws -> (CGImage, [CFString: Any]) {
        if UTType.of(url)?.conforms(to: .svg) == true {
            return (try rasterizeSVG(url, options: options), [:])
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            throw ConversionError.readFailed(url.lastPathComponent)
        }
        let w = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let h = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let maxSide = targetMaxSide(width: w, height: h, scale: options.scale)
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,   // bake in EXIF orientation
            kCGImageSourceThumbnailMaxPixelSize: max(maxSide, 1),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else {
            throw ConversionError.readFailed(url.lastPathComponent)
        }
        return (image, props)
    }

    static func targetMaxSide(width: Int, height: Int, scale: ScaleOption) -> Int {
        let longest = max(width, height)
        switch scale {
        case .percent(let p): return max(1, longest * p / 100)
        case .maxPixels(let px): return min(longest, px)
        }
    }

    static func rasterizeSVG(_ url: URL, options: ConversionOptions) throws -> CGImage {
        guard let ns = NSImage(contentsOf: url) else { throw ConversionError.readFailed(url.lastPathComponent) }
        // Render SVGs at 2× their intrinsic size by default so they're crisp.
        let base = ns.size.width > 0 ? ns.size : CGSize(width: 512, height: 512)
        let full = max(base.width, base.height) * 2
        let target = CGFloat(targetMaxSide(width: Int(full), height: Int(full), scale: options.scale))
        let factor = target / max(base.width, base.height)
        let size = CGSize(width: (base.width * factor).rounded(), height: (base.height * factor).rounded())
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ConversionError.readFailed(url.lastPathComponent)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ns.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let img = ctx.makeImage() else { throw ConversionError.readFailed(url.lastPathComponent) }
        return img
    }

    /// JPEG has no alpha; composite onto white so transparent areas don't turn black.
    static func flattened(_ image: CGImage) -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: break
        }
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return ctx.makeImage() ?? image
    }

    static func writeRaster(input: URL, output: URL, target: ConversionTarget, options: ConversionOptions) throws {
        var (image, sourceProps) = try loadImage(input, options: options)
        if target == .jpg { image = flattened(image) }
        let type = utType(for: target)
        guard let dest = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil) else {
            throw ConversionError.writeFailed("Encoder for \(target.label) unavailable")
        }
        var props: [CFString: Any] = [:]
        if !options.stripMetadata {
            // Keep EXIF/GPS/TIFF etc., but orientation is now baked in and dimensions changed.
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
                if let v = sourceProps[key] { props[key] = v }
            }
            if var tiff = sourceProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                props[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        props[kCGImagePropertyOrientation] = 1
        if [.jpg, .heic, .webp].contains(target) {
            props[kCGImageDestinationLossyCompressionQuality] = min(max(options.quality, 0.1), 1.0)
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ConversionError.writeFailed(output.lastPathComponent) }
    }

    static func writeWebPExternally(_ encoder: WebPEncoder, input: URL, output: URL, options: ConversionOptions, progress: @escaping ProgressHandler) async throws {
        // Normalise orientation/scale via ImageIO first, then hand a PNG to the encoder.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var pngOpts = options
        pngOpts.stripMetadata = true
        try writeRaster(input: input, output: tmp, target: .png, options: pngOpts)
        let q = Int((min(max(options.quality, 0.1), 1.0) * 100).rounded())
        switch encoder {
        case .ffmpeg(let ffmpeg):
            try await FFmpegRunner.run(ffmpeg: ffmpeg, arguments: ["-i", tmp.path, "-c:v", "libwebp", "-quality", "\(q)", output.path],
                                       duration: nil, progress: progress)
        case .cwebp(let cwebp):
            try await ExternalTools.run(cwebp, ["-quiet", "-q", "\(q)", tmp.path, "-o", output.path])
        case .imageIO:
            break
        }
    }

    // MARK: - PDF

    static func writePDF(from inputs: [URL], to output: URL, options: ConversionOptions, progress: ProgressHandler? = nil) throws {
        let doc = PDFDocument()
        for (i, url) in inputs.enumerated() {
            try Task.checkCancellation()
            let (cg, _) = try loadImage(url, options: options)
            let ns = NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
            guard let page = PDFPage(image: ns) else { throw ConversionError.writeFailed("Couldn't make PDF page from \(url.lastPathComponent)") }
            doc.insert(page, at: doc.pageCount)
            progress?(Double(i + 1) / Double(inputs.count) * 0.95)
        }
        guard doc.write(to: output) else { throw ConversionError.writeFailed(output.lastPathComponent) }
    }
}
