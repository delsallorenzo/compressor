import Foundation

struct GIFEngine {
    /// Pipeline:
    /// - if gifski available: ffmpeg decode -> PNG frames in tmp -> gifski (top quality)
    /// - else: ffmpeg palettegen + paletteuse fallback
    static func compress(
        input: URL,
        output: URL,
        preset: Preset,
        progress: @escaping (Double) -> Void
    ) async throws {
        guard let ff = Binary.ffmpeg.url else { throw EngineError.binaryMissing("ffmpeg") }

        let fps = preset.gifFps
        let width = preset.gifWidth

        if let gifski = Binary.gifski.url {
            try await runGifski(ff: ff, gifski: gifski, input: input, output: output,
                                fps: fps, width: width, quality: preset.quality, progress: progress)
        } else {
            try await runFFmpegPalette(ff: ff, input: input, output: output,
                                       fps: fps, width: width, progress: progress)
        }
    }

    private static func runGifski(
        ff: URL, gifski: URL, input: URL, output: URL,
        fps: Int, width: Int, quality: Double,
        progress: @escaping (Double) -> Void
    ) async throws {
        let tmp = try FileManager.default.url(for: .itemReplacementDirectory,
                                              in: .userDomainMask,
                                              appropriateFor: output, create: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let pattern = tmp.appendingPathComponent("f_%06d.png").path

        // Decode frames
        let duration = (try? await VideoEngine.probeDuration(input: input)) ?? 0
        let decodeArgs = [
            "-y", "-hide_banner", "-i", input.path,
            "-vf", "fps=\(fps),scale=\(width):-2:flags=lanczos",
            pattern
        ]
        try await Pipeline.runFFmpeg(ff: ff, args: decodeArgs, durationSec: duration) { p in
            progress(p * 0.5)
        }

        // Encode with gifski
        let q = Int(quality * 80 + 20)  // 20..100
        let frames = try FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "png" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { $0.path }

        guard !frames.isEmpty else { throw EngineError.io("No frames decoded") }

        var args = ["--fps", "\(fps)", "--quality", "\(q)", "-o", output.path]
        args += frames

        let total = Double(frames.count)
        var done = 0.0
        let code = try await ProcessRunner.run(executable: gifski, args: args) { line in
            // gifski prints "Frame N / M"
            if let r = line.range(of: #"Frame (\d+)"#, options: .regularExpression),
               let n = Int(line[r].replacingOccurrences(of: "Frame ", with: "")) {
                done = Double(n)
                progress(0.5 + min(0.5, done / max(total, 1) * 0.5))
            }
        }
        if code != 0 { throw EngineError.nonZeroExit(code, "gifski") }
        progress(1.0)
    }

    private static func runFFmpegPalette(
        ff: URL, input: URL, output: URL,
        fps: Int, width: Int,
        progress: @escaping (Double) -> Void
    ) async throws {
        let tmpPalette = FileManager.default.temporaryDirectory
            .appendingPathComponent("palette_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpPalette) }

        let duration = (try? await VideoEngine.probeDuration(input: input)) ?? 0

        let p1 = ["-y", "-i", input.path,
                  "-vf", "fps=\(fps),scale=\(width):-2:flags=lanczos,palettegen=stats_mode=diff",
                  tmpPalette.path]
        try await Pipeline.runFFmpeg(ff: ff, args: p1, durationSec: duration) { p in
            progress(p * 0.4)
        }

        let p2 = ["-y", "-i", input.path, "-i", tmpPalette.path,
                  "-lavfi", "fps=\(fps),scale=\(width):-2:flags=lanczos[x];[x][1:v]paletteuse=dither=sierra2_4a",
                  output.path]
        try await Pipeline.runFFmpeg(ff: ff, args: p2, durationSec: duration) { p in
            progress(0.4 + p * 0.6)
        }
    }
}
