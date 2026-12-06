import Foundation

struct AudioEngine {
    static func compress(
        input: URL,
        output: URL,
        preset: Preset,
        progress: @escaping (Double) -> Void
    ) async throws {
        guard let ff = Binary.ffmpeg.url else { throw EngineError.binaryMissing("ffmpeg") }

        let outURL = output.deletingPathExtension().appendingPathExtension(preset.audioCodec.ext)
        var args = ["-y", "-hide_banner", "-i", input.path,
                    "-c:a", preset.audioCodec.ffmpegName]

        if !preset.audioCodec.lossless {
            args += ["-b:a", "\(preset.audioBitrateKbps)k"]
        }
        if let ac = preset.audioChannels.ffmpegAC { args += ["-ac", "\(ac)"] }
        if let hz = preset.audioSampleRate.hz { args += ["-ar", "\(hz)"] }
        if preset.loudnessNormalize {
            args += ["-af", "loudnorm=I=\(preset.loudnessTargetLUFS):TP=-1.5:LRA=11"]
        }
        if preset.stripMetadata { args += ["-map_metadata", "-1"] }
        args.append(outURL.path)

        let duration = (try? await VideoEngine.probeDuration(input: input)) ?? 0
        try await Pipeline.runFFmpeg(ff: ff, args: args, durationSec: duration, progress: progress)
    }
}
