@preconcurrency import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Audio & video via AVFoundation, falling back to ffmpeg for formats AVFoundation can't read or write.
public struct MediaConverter: FormatConverter {
    /// Resolved ffmpeg binary, if any. Determines which targets are offered.
    public let ffmpegPath: String?

    public init(ffmpegPath: String?) { self.ffmpegPath = ffmpegPath }

    static let audioInputs: [UTType] = [.mp3, .mpeg4Audio, .wav, .aiff, .flacAudio, .oggAudio, UTType("public.aac-audio") ?? .audio,
                                        UTType("com.apple.coreaudio-format") ?? .audio]
    static let videoInputs: [UTType] = [.quickTimeMovie, .mpeg4Movie, .mkvVideo, .avi, .webmVideo, UTType("com.apple.m4v-video") ?? .movie]

    /// Extensions AVFoundation decodes natively.
    static let nativeReadable: Set<String> = ["mov", "mp4", "m4v", "m4a", "wav", "aif", "aiff", "aifc", "caf", "mp3", "aac", "flac"]

    public var supportedInputs: [UTType] {
        ffmpegPath == nil
            ? (Self.audioInputs + Self.videoInputs).filter { t in t.preferredFilenameExtension.map(Self.nativeReadable.contains) ?? false }
            : Self.audioInputs + Self.videoInputs
    }

    public static func isVideo(_ t: UTType) -> Bool { t.conforms(to: .movie) || videoInputs.contains { t.conforms(to: $0) } }

    public func supportedOutputs(for input: UTType) -> [ConversionTarget] {
        let hasFF = ffmpegPath != nil
        if Self.isVideo(input) {
            var t: [ConversionTarget] = [.mp4, .mp4hevc, .mov, .gif, .m4a]
            if hasFF { t.append(.mp3) }
            if input.conforms(to: .quickTimeMovie) { t.removeAll { $0 == .mov } }
            return t
        }
        var t: [ConversionTarget] = [.m4a, .wav, .aiff]
        if hasFF { t.insert(.mp3, at: 0); t.append(.flac) }
        if input.conforms(to: .mpeg4Audio) { t.removeAll { $0 == .m4a } }
        if input.conforms(to: .wav) { t.removeAll { $0 == .wav } }
        if input.conforms(to: .aiff) { t.removeAll { $0 == .aiff } }
        if input.conforms(to: .mp3) { t.removeAll { $0 == .mp3 } }
        if input.conforms(to: .flacAudio) { t.removeAll { $0 == .flac } }
        return t
    }

    public func convert(inputURL: URL, target: ConversionTarget, options: ConversionOptions, progress: @escaping ProgressHandler) async throws -> URL {
        let out = OutputNaming.outputURL(for: inputURL, extension: target.fileExtension, options: options)
        if options.overwrite { try OutputNaming.prepare(out) }
        let native = Self.nativeReadable.contains(inputURL.pathExtension.lowercased()) && ![.mp3, .flac].contains(target)

        do {
            if native {
                switch target {
                case .m4a, .wav, .aiff:
                    try await AudioTranscoder.transcode(input: inputURL, output: out, target: target, options: options, progress: progress)
                case .mp4, .mp4hevc, .mov:
                    try await VideoExporter.export(input: inputURL, output: out, target: target, options: options, progress: progress)
                case .gif:
                    try await GIFMaker.make(input: inputURL, output: out, options: options, progress: progress)
                default:
                    throw ConversionError.unsupportedTarget(input: inputURL.pathExtension, target: target.label)
                }
            } else {
                guard let ffmpeg = ffmpegPath else { throw ConversionError.toolMissing("ffmpeg") }
                let duration = try? await AVURLAsset(url: inputURL).load(.duration).seconds
                try await FFmpegRunner.run(ffmpeg: ffmpeg, arguments: Self.ffmpegArguments(input: inputURL, output: out, target: target, options: options),
                                           duration: duration, progress: progress)
            }
        } catch {
            try? FileManager.default.removeItem(at: out)   // don't leave partial files behind
            throw error
        }
        progress(1)
        return out
    }

    static func ffmpegArguments(input: URL, output: URL, target: ConversionTarget, options o: ConversionOptions) -> [String] {
        var a = ["-i", input.path]
        let audio = ["-ar", "\(Int(o.sampleRate))", "-ac", o.mono ? "1" : "2"]
        let kbps = "\(o.audioBitrate / 1000)k"
        let crf: String = switch o.videoQuality { case .high: "18"; case .balanced: "23"; case .compact: "28" }
        let height: Int? = switch o.resolution { case .original: nil; case .p1080: 1080; case .p720: 720 }
        let scale = height.map { ["-vf", "scale=-2:'min(\($0),ih)'"] } ?? []

        switch target {
        case .mp3: a += ["-vn", "-c:a", "libmp3lame", "-b:a", kbps] + audio
        case .flac: a += ["-vn", "-c:a", "flac"] + audio
        case .m4a: a += ["-vn", "-c:a", "aac", "-b:a", kbps] + audio
        case .wav: a += ["-vn", "-c:a", "pcm_s16le"] + audio
        case .aiff: a += ["-vn", "-c:a", "pcm_s16be"] + audio
        case .mp4, .mov:
            a += ["-c:v", "libx264", "-crf", crf, "-preset", "medium", "-pix_fmt", "yuv420p"] + scale
            a += o.muteAudio ? ["-an"] : ["-c:a", "aac", "-b:a", "160k"]
            if target == .mp4 { a += ["-movflags", "+faststart"] }
        case .mp4hevc:
            a += ["-c:v", "hevc_videotoolbox", "-q:v", o.videoQuality == .high ? "75" : o.videoQuality == .balanced ? "60" : "45", "-tag:v", "hvc1"] + scale
            a += o.muteAudio ? ["-an"] : ["-c:a", "aac", "-b:a", "160k"]
            a += ["-movflags", "+faststart"]
        case .gif:
            let w = GIFMaker.maxSide(for: o)
            a += ["-vf", "fps=\(GIFMaker.fps),scale='min(\(w),iw)':-2:flags=lanczos,split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse", "-loop", "0"]
        default: break
        }
        return a + [output.path]
    }
}

/// Lets non-Sendable AVFoundation objects cross into @Sendable callbacks we fully control.
final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

// MARK: - Audio (AVAssetReader → AVAssetWriter)

enum AudioTranscoder {
    static func transcode(input: URL, output: URL, target: ConversionTarget, options: ConversionOptions, progress: @escaping ProgressHandler) async throws {
        let asset = AVURLAsset(url: input)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw ConversionError.readFailed("No audio track in \(input.lastPathComponent)")
        }
        let duration = try await asset.load(.duration).seconds
        let channels = options.mono ? 1 : 2

        let reader = try AVAssetReader(asset: asset)
        let bigEndian = target == .aiff
        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: options.sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: bigEndian,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: pcm)
        readerOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOutput) else { throw ConversionError.readFailed("Can't decode audio") }
        reader.add(readerOutput)

        let fileType: AVFileType = switch target { case .wav: .wav; case .aiff: .aiff; default: .m4a }
        let writer = try AVAssetWriter(outputURL: output, fileType: fileType)
        let writerSettings: [String: Any]
        if target == .m4a {
            // AAC tops out lower for mono.
            let bitrate = min(options.audioBitrate, channels == 1 ? 160_000 : 320_000)
            writerSettings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: options.sampleRate,
                              AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: bitrate]
        } else {
            writerSettings = pcm
        }
        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: writerSettings)
        writerInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(writerInput) else { throw ConversionError.writeFailed("Unsupported audio settings for \(target.label)") }
        writer.add(writerInput)

        guard reader.startReading() else { throw ConversionError.readFailed(reader.error?.localizedDescription ?? "Reader failed") }
        guard writer.startWriting() else { throw ConversionError.writeFailed(writer.error?.localizedDescription ?? "Writer failed") }
        writer.startSession(atSourceTime: .zero)

        let box = UncheckedBox((reader, readerOutput, writer, writerInput))
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let queue = DispatchQueue(label: "dropconvert.audio")
                box.value.3.requestMediaDataWhenReady(on: queue) {
                    let (reader, output, writer, input) = box.value
                    while input.isReadyForMoreMediaData {
                        if reader.status == .reading, let buffer = output.copyNextSampleBuffer() {
                            if duration > 0 { progress(min(buffer.presentationTimeStamp.seconds / duration, 0.99)) }
                            if !input.append(buffer) {
                                reader.cancelReading()
                                cont.resume(throwing: ConversionError.writeFailed(writer.error?.localizedDescription ?? "Append failed"))
                                return
                            }
                        } else {
                            input.markAsFinished()
                            if reader.status == .failed || reader.status == .cancelled {
                                writer.cancelWriting()
                                cont.resume(throwing: reader.status == .cancelled ? ConversionError.cancelled
                                            : ConversionError.readFailed(reader.error?.localizedDescription ?? "Read failed"))
                                return
                            }
                            writer.finishWriting {
                                let writer = box.value.2
                                if writer.status == .completed { cont.resume() }
                                else { cont.resume(throwing: ConversionError.writeFailed(writer.error?.localizedDescription ?? "Write failed")) }
                            }
                            return
                        }
                    }
                }
            }
        } onCancel: {
            box.value.0.cancelReading()
        }
    }
}

// MARK: - Video (AVAssetExportSession)

enum VideoExporter {
    static func preset(for target: ConversionTarget, options: ConversionOptions) -> String {
        let hevc = target == .mp4hevc
        switch (options.resolution, options.videoQuality) {
        case (.p720, _): return AVAssetExportPreset1280x720
        case (.p1080, _): return hevc ? AVAssetExportPresetHEVC1920x1080 : AVAssetExportPreset1920x1080
        case (.original, .compact): return hevc ? AVAssetExportPresetHEVC1920x1080 : AVAssetExportPresetMediumQuality
        case (.original, _): return hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        }
    }

    static func export(input: URL, output: URL, target: ConversionTarget, options: ConversionOptions, progress: @escaping ProgressHandler) async throws {
        let source = AVURLAsset(url: input)
        var asset: AVAsset = source
        if options.muteAudio {
            let comp = AVMutableComposition()
            let duration = try await source.load(.duration)
            for track in try await source.loadTracks(withMediaType: .video) {
                let ct = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                try ct?.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
                ct?.preferredTransform = try await track.load(.preferredTransform)
            }
            asset = comp
        }
        let presetName = preset(for: target, options: options)
        guard let session = AVAssetExportSession(asset: asset, presetName: presetName) else {
            throw ConversionError.writeFailed("Export preset unavailable")
        }
        session.outputURL = output
        session.outputFileType = target == .mov ? .mov : .mp4
        session.shouldOptimizeForNetworkUse = target != .mov

        let box = UncheckedBox(session)
        let poll = Task {
            while !Task.isCancelled {
                progress(Double(box.value.progress) * 0.99)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { poll.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                box.value.exportAsynchronously { c.resume() }
            }
        } onCancel: {
            box.value.cancelExport()
        }
        switch session.status {
        case .completed: return
        case .cancelled: throw ConversionError.cancelled
        default: throw ConversionError.writeFailed(session.error?.localizedDescription ?? "Export failed")
        }
    }
}

// MARK: - Animated GIF (AVAssetImageGenerator → ImageIO)

enum GIFMaker {
    static let fps = 10
    static let maxFrames = 300

    static func maxSide(for o: ConversionOptions) -> Int {
        switch o.resolution { case .original: 480; case .p1080: 720; case .p720: 480 }
    }

    static func make(input: URL, output: URL, options: ConversionOptions, progress: @escaping ProgressHandler) async throws {
        let asset = AVURLAsset(url: input)
        let duration = try await asset.load(.duration).seconds
        guard duration > 0 else { throw ConversionError.readFailed("Video has no duration") }
        var frameCount = Int(duration * Double(fps))
        var step = 1.0 / Double(fps)
        if frameCount > maxFrames { frameCount = maxFrames; step = duration / Double(maxFrames) }
        frameCount = max(frameCount, 1)

        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxSide(for: options), height: maxSide(for: options))
        gen.requestedTimeToleranceBefore = CMTime(seconds: step / 2, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: step / 2, preferredTimescale: 600)

        guard let dest = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString, frameCount, nil) else {
            throw ConversionError.writeFailed(output.lastPathComponent)
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: step, kCGImagePropertyGIFUnclampedDelayTime: step]] as CFDictionary

        for i in 0..<frameCount {
            try Task.checkCancellation()
            let t = CMTime(seconds: Double(i) * step, preferredTimescale: 600)
            let (image, _) = try await gen.image(at: t)
            CGImageDestinationAddImage(dest, image, frameProps)
            progress(Double(i + 1) / Double(frameCount) * 0.95)
        }
        guard CGImageDestinationFinalize(dest) else { throw ConversionError.writeFailed(output.lastPathComponent) }
    }
}
