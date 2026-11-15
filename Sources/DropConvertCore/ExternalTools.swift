import Foundation

/// Locates optional CLI tools (`ffmpeg`, `pandoc`).
public enum ExternalTools {
    static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/opt/local/bin"]

    /// Returns the custom path if executable, otherwise searches common install locations.
    public static func locate(_ name: String, custom: String? = nil) -> String? {
        let fm = FileManager.default
        if let custom, !custom.isEmpty, fm.isExecutableFile(atPath: custom) { return custom }
        for dir in searchPaths {
            let p = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    private static let encoderCache = LockedCache()

    /// Whether an ffmpeg build includes a given encoder (e.g. "libwebp"). Cached per binary.
    public static func ffmpegHasEncoder(_ ffmpeg: String, _ encoder: String) -> Bool {
        let list = encoderCache.value(for: ffmpeg) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ffmpeg)
            p.arguments = ["-hide_banner", "-encoders"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = Pipe()
            guard (try? p.run()) != nil else { return "" }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        }
        return list.range(of: "\\s\(encoder)\\s", options: .regularExpression) != nil
    }

    /// Runs a tool to completion, throwing with its stderr on failure.
    static func run(_ path: String, _ args: [String]) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            p.terminationHandler = { _ in c.resume() }
            do { try p.run() } catch { p.terminationHandler = nil; c.resume(throwing: error) }
        }
        if p.terminationStatus != 0 {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw ConversionError.toolFailed(tool: URL(fileURLWithPath: path).lastPathComponent, message: msg)
        }
    }

    public static func version(of path: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = path.hasSuffix("ffmpeg") ? ["-version"] : ["--version"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8)?.split(separator: "\n").first.map(String.init)
    }
}

/// Runs ffmpeg with progress reporting. Cancels the process if the Task is cancelled.
enum FFmpegRunner {
    static func run(ffmpeg: String, arguments: [String], duration: Double?, progress: @escaping ProgressHandler) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = ["-hide_banner", "-nostdin", "-y", "-progress", "pipe:1", "-nostats"] + arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        let errBuffer = LockedBuffer()
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { errBuffer.append(d) }
        }
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return }
            // Without a known duration, read it from ffmpeg's "Duration: HH:MM:SS.xx" banner.
            let total = (duration ?? 0) > 0 ? duration : Self.parseDuration(errBuffer.string)
            for line in s.split(separator: "\n") where line.hasPrefix("out_time_us=") {
                if let us = Double(line.split(separator: "=").last ?? ""), let total, total > 0 {
                    progress(min(max(us / 1_000_000 / total, 0), 0.99))
                }
            }
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { p in
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    if p.terminationReason == .uncaughtSignal {
                        cont.resume(throwing: ConversionError.cancelled)
                    } else if p.terminationStatus == 0 {
                        cont.resume()
                    } else {
                        let log = errBuffer.string
                        if log.contains("does not contain any stream") || log.contains("matches no streams") {
                            cont.resume(throwing: ConversionError.readFailed("No matching audio/video track in the input"))
                        } else {
                            let msg = log.split(separator: "\n").suffix(3).joined(separator: " ")
                            cont.resume(throwing: ConversionError.toolFailed(tool: "ffmpeg", message: msg))
                        }
                    }
                }
                do { try process.run() } catch {
                    cont.resume(throwing: ConversionError.toolFailed(tool: "ffmpeg", message: error.localizedDescription))
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        progress(1)
    }

    static func parseDuration(_ log: String) -> Double? {
        guard let r = log.range(of: #"Duration: (\d+):(\d+):(\d+(\.\d+)?)"#, options: .regularExpression) else { return nil }
        let parts = log[r].dropFirst("Duration: ".count).split(separator: ":").compactMap { Double($0) }
        guard parts.count == 3 else { return nil }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }
}

final class LockedBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    var string: String { lock.lock(); defer { lock.unlock() }; return String(data: data, encoding: .utf8) ?? "" }
}

final class LockedCache: @unchecked Sendable {
    private var store: [String: String] = [:]
    private let lock = NSLock()
    func value(for key: String, compute: () -> String) -> String {
        lock.lock(); defer { lock.unlock() }
        if let v = store[key] { return v }
        let v = compute()
        store[key] = v
        return v
    }
}
