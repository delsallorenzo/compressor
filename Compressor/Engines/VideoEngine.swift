import Foundation

enum EngineError: Error, LocalizedError {
    case binaryMissing(String)
    case nonZeroExit(Int32, String)
    case unsupported(String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .binaryMissing(let n): return "Binary not found: \(n)"
        case .nonZeroExit(let c, let n): return "\(n) exited \(c)"
        case .unsupported(let s): return "Unsupported: \(s)"
        case .io(let s): return s
        }
    }
}

struct VideoEngine {
    static func compress(
        input: URL,
        output: URL,
        preset: Preset,
        progress: @escaping (Double) -> Void
    ) async throws {
        guard let ff = Binary.ffmpeg.url else { throw EngineError.binaryMissing("ffmpeg") }

        let durationSec = (try? await probeDuration(input: input)) ?? 0
        let outURL = output.deletingPathExtension().appendingPathExtension(preset.videoContainer.ext)

        // 2-pass only meaningful for bitrate / target-size modes with H.264/H.265/VP9/AV1
        let useTwoPass = preset.twoPass && shouldUseTwoPass(preset: preset)

        if useTwoPass {
            // Pass 1: discard output, write stats
            let logPrefix = FileManager.default.temporaryDirectory
                .appendingPathComponent("ff2pass_\(UUID().uuidString)").path
            defer {
                try? FileManager.default.removeItem(atPath: logPrefix + "-0.log")
                try? FileManager.default.removeItem(atPath: logPrefix + "-0.log.mbtree")
                try? FileManager.default.removeItem(atPath: logPrefix + "-0.log.cutree") // x265
            }

            var args1 = buildArgs(input: input, output: URL(fileURLWithPath: "/dev/null"),
                                  preset: preset, durationSec: durationSec, pass: 1, passLog: logPrefix)
            // override format for /dev/null
            args1 = args1.filter { $0 != outURL.path }
            args1 += ["-f", "null", "/dev/null"]
            try await Pipeline.runFFmpeg(ff: ff, args: args1, durationSec: durationSec) { p in
                progress(p * 0.5)
            }

            let args2 = buildArgs(input: input, output: outURL, preset: preset,
                                  durationSec: durationSec, pass: 2, passLog: logPrefix)
            try await Pipeline.runFFmpeg(ff: ff, args: args2, durationSec: durationSec) { p in
                progress(0.5 + p * 0.5)
            }
        } else {
            let args = buildArgs(input: input, output: outURL, preset: preset,
                                 durationSec: durationSec, pass: nil, passLog: nil)
            try await Pipeline.runFFmpeg(ff: ff, args: args, durationSec: durationSec, progress: progress)
        }
    }

    private static func shouldUseTwoPass(preset: Preset) -> Bool {
        switch preset.videoCodec {
        case .h264, .h265, .vp9, .av1: break
        case .prores: return false
        }
        switch preset.sizingMode {
        case .quality: return false
        case .targetBitrate, .targetSizeMB: return true
        }
    }

    private static func buildArgs(
        input: URL, output: URL, preset: Preset, durationSec: Double,
        pass: Int?, passLog: String?
    ) -> [String] {
        let crf = Int((1.0 - preset.quality) * 14.0 + 18.0)
        var args: [String] = ["-y", "-hide_banner", "-i", input.path]

        // ---- Video filters
        var vfilters: [String] = []
        if let w = preset.maxWidth {
            vfilters.append("scale=min(\(w)\\,iw):-2:flags=lanczos")
        }
        if !vfilters.isEmpty {
            args += ["-vf", vfilters.joined(separator: ",")]
        }
        if let fps = preset.fps { args += ["-r", "\(fps)"] }

        // ---- Video codec
        args += ["-c:v", preset.videoCodec.ffmpegName]
        switch preset.videoCodec {
        case .h264, .h265:
            args += ["-preset", "medium", "-pix_fmt", "yuv420p"]
            switch preset.sizingMode {
            case .quality:
                args += ["-crf", "\(crf)"]
            case .targetBitrate(let kbps):
                args += ["-b:v", "\(kbps)k", "-maxrate", "\(kbps * 2)k", "-bufsize", "\(kbps * 4)k"]
            case .targetSizeMB(let mb):
                let bitsTotal = mb * 1024 * 1024 * 8
                let audioReserve: Double = preset.dropAudio ? 0 : 128_000
                let kbps = max(100, Int((bitsTotal / max(durationSec, 1) - audioReserve) / 1000))
                args += ["-b:v", "\(kbps)k"]
            }
            // Apple QuickLook/Preview/QuickTime need hvc1 tag for HEVC in mp4/mov
            if preset.videoCodec == .h265 && (preset.videoContainer == .mp4 || preset.videoContainer == .mov) {
                args += ["-tag:v", "hvc1"]
            }
            // faststart = moov atom at start = streamable + QuickLook works without full download
            if preset.videoContainer == .mp4 || preset.videoContainer == .mov {
                args += ["-movflags", "+faststart"]
            }
            if let pass, let passLog {
                args += ["-pass", "\(pass)", "-passlogfile", passLog]
            }
        case .vp9:
            switch preset.sizingMode {
            case .quality:    args += ["-b:v", "0", "-crf", "\(crf + 5)"]
            case .targetBitrate(let k): args += ["-b:v", "\(k)k"]
            case .targetSizeMB(let mb):
                let kbps = max(100, Int(mb * 1024 * 8 / max(durationSec, 1)) - 128)
                args += ["-b:v", "\(kbps)k"]
            }
            args += ["-row-mt", "1"]
            if let pass, let passLog { args += ["-pass", "\(pass)", "-passlogfile", passLog] }
        case .av1:
            switch preset.sizingMode {
            case .quality: args += ["-crf", "\(crf + 5)", "-b:v", "0"]
            case .targetBitrate(let k): args += ["-b:v", "\(k)k"]
            case .targetSizeMB(let mb):
                let kbps = max(100, Int(mb * 1024 * 8 / max(durationSec, 1)) - 128)
                args += ["-b:v", "\(kbps)k"]
            }
            args += ["-cpu-used", "6"]
            if let pass, let passLog { args += ["-pass", "\(pass)", "-passlogfile", passLog] }
        case .prores:
            args += ["-profile:v", "2"]
        }

        // ---- Audio
        if preset.dropAudio {
            args += ["-an"]
        } else {
            // codec inherits .aac default unless user changed (we use preset.audioCodec for audio jobs;
            // for video jobs we keep AAC unless user overrides via audioCodec — here we use audioCodec
            // only if it makes sense in container, else AAC)
            let audioCodecName = videoContainerCompatibleAudio(preset)
            args += ["-c:a", audioCodecName, "-b:a", "\(preset.audioBitrateKbps)k"]
            if let ac = preset.audioChannels.ffmpegAC { args += ["-ac", "\(ac)"] }
            if let hz = preset.audioSampleRate.hz { args += ["-ar", "\(hz)"] }
            if preset.loudnessNormalize {
                let target = preset.loudnessTargetLUFS
                args += ["-af", "loudnorm=I=\(target):TP=-1.5:LRA=11"]
            }
        }

        if preset.stripMetadata { args += ["-map_metadata", "-1"] }

        // pass-1 output is null elsewhere
        if pass != 1 {
            args.append(output.path)
        }
        return args
    }

    private static func videoContainerCompatibleAudio(_ preset: Preset) -> String {
        switch preset.videoContainer {
        case .mp4, .mov: return "aac"
        case .mkv:       return preset.audioCodec.ffmpegName
        case .webm:      return "libopus"
        }
    }

    static func probeDuration(input: URL) async throws -> Double {
        guard let probe = Binary.ffprobe.url else { return 0 }
        let pipe = Pipe()
        let p = Process()
        p.executableURL = probe
        p.arguments = ["-v", "error", "-show_entries", "format=duration",
                       "-of", "default=noprint_wrappers=1:nokey=1", input.path]
        p.standardOutput = pipe
        p.standardError = Pipe()
        try p.run()
        p.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Double(s) ?? 0
    }
}

enum Pipeline {
    static func runFFmpeg(
        ff: URL,
        args: [String],
        durationSec: Double,
        progress: @escaping (Double) -> Void
    ) async throws {
        let result = try await ProcessRunner.runDetailed(executable: ff, args: args) { line in
            if durationSec > 0,
               let r = line.range(of: #"time=(\d+):(\d+):(\d+\.\d+)"#, options: .regularExpression) {
                let m = String(line[r])
                let parts = m.replacingOccurrences(of: "time=", with: "").split(separator: ":")
                if parts.count == 3,
                   let h = Double(parts[0]), let mn = Double(parts[1]), let s = Double(parts[2]) {
                    let cur = h * 3600 + mn * 60 + s
                    progress(min(1.0, cur / durationSec))
                }
            }
        }
        if result.exitCode != 0 {
            let tail = result.stderrTail.suffix(10).joined(separator: " | ")
            throw EngineError.io("ffmpeg exited \(result.exitCode): \(tail)")
        }
        progress(1.0)
    }
}
