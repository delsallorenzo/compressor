import Foundation
import SwiftUI

@MainActor
final class JobQueue: ObservableObject {
    @Published var jobs: [Job] = []
    /// nil = save next to the original file. Persisted across launches.
    @Published var outputDirectory: URL? = UserDefaults.standard.url(forKey: "outputDirectory") {
        didSet { UserDefaults.standard.set(outputDirectory, forKey: "outputDirectory") }
    }

    private let semaphore: AsyncSemaphore
    init(maxConcurrent: Int = 2) {
        self.semaphore = AsyncSemaphore(value: maxConcurrent)
    }

    func add(urls: [URL]) {
        for u in urls {
            let job = Job(inputURL: u)
            if job.kind == .unknown { continue }
            jobs.append(job)
            Task { await self.refreshEstimate(job) }
            if job.kind == .pdf {
                Task.detached {
                    let name = PDFEngine.colorProfileName(input: u)
                    await MainActor.run { job.colorProfileName = name }
                }
            }
        }
    }

    func remove(_ job: Job) {
        jobs.removeAll { $0.id == job.id }
    }

    func clearDone() {
        jobs.removeAll {
            if case .done = $0.status { return true }
            return false
        }
    }

    func runAll() {
        for j in jobs {
            if case .queued = j.status { run(j) }
        }
    }

    func refreshEstimate(_ job: Job) async {
        let preset = job.preset
        let kind = job.kind
        let url = job.inputURL
        let est = await SizePredictor.estimate(input: url, kind: kind, preset: preset)
        await MainActor.run { job.estimatedBytes = est }
    }

    func run(_ job: Job) {
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.semaphore.wait()
            defer { Task { await self.semaphore.signal() } }

            await MainActor.run { job.status = .running(progress: 0) }

            do {
                let outURL = await self.outputURL(for: job)
                try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                let preset = await job.preset
                let realOutURL = try await self.dispatch(job: job, output: outURL, preset: preset)

                let originalBytes = await job.originalSize
                let newBytes = (try? realOutURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) } ?? 0

                // Skip-if-larger: if output ≥ original, copy original instead
                let (finalURL, finalBytes, keptOriginal): (URL, Int64, Bool) = {
                    if preset.skipIfLarger && newBytes >= originalBytes && originalBytes > 0 {
                        let copyURL = realOutURL
                            .deletingPathExtension()
                            .appendingPathExtension(job.inputURL.pathExtension)
                        try? FileManager.default.removeItem(at: realOutURL)
                        try? FileManager.default.removeItem(at: copyURL)
                        try? FileManager.default.copyItem(at: job.inputURL, to: copyURL)
                        return (copyURL, originalBytes, true)
                    }
                    return (realOutURL, newBytes, false)
                }()

                // Delete source if requested AND we actually produced a smaller output
                if preset.deleteSourceOnSuccess && !keptOriginal {
                    try? FileManager.default.trashItem(at: job.inputURL, resultingItemURL: nil)
                }

                await MainActor.run {
                    job.status = .done(outputURL: finalURL, originalBytes: originalBytes, newBytes: finalBytes, keptOriginal: keptOriginal)
                }
            } catch {
                await MainActor.run {
                    job.status = .failed(error.localizedDescription)
                }
            }
        }
    }

    private func dispatch(job: Job, output: URL, preset: Preset) async throws -> URL {
        let progressHandler: (Double) -> Void = { p in
            Task { @MainActor in
                job.status = .running(progress: p)
            }
        }
        switch job.kind {
        case .video:
            try await VideoEngine.compress(input: job.inputURL, output: output, preset: preset, progress: progressHandler)
            return output.deletingPathExtension().appendingPathExtension(preset.videoContainer.ext)
        case .gif:
            try await GIFEngine.compress(input: job.inputURL, output: output, preset: preset, progress: progressHandler)
            return output
        case .image:
            try await ImageEngine.compress(input: job.inputURL, output: output, preset: preset, progress: progressHandler)
            return output.deletingPathExtension().appendingPathExtension(preset.imageFormat.ext)
        case .pdf:
            try await PDFEngine.compress(input: job.inputURL, output: output, preset: preset, progress: progressHandler)
            return output
        case .audio:
            try await AudioEngine.compress(input: job.inputURL, output: output, preset: preset, progress: progressHandler)
            return output.deletingPathExtension().appendingPathExtension(preset.audioCodec.ext)
        case .unknown:
            throw EngineError.unsupported(job.inputURL.pathExtension)
        }
    }

    private func outputURL(for job: Job) -> URL {
        let base = job.inputURL.deletingPathExtension().lastPathComponent
        let ext = defaultOutputExt(for: job)
        let dir = outputDirectory ?? job.inputURL.deletingLastPathComponent()
        return dir.appendingPathComponent("\(base)_compressed.\(ext)")
    }

    private func defaultOutputExt(for job: Job) -> String {
        switch job.kind {
        case .video: return job.preset.videoContainer.ext
        case .gif: return "gif"
        case .image: return job.preset.imageFormat.ext
        case .pdf: return "pdf"
        case .audio: return job.preset.audioCodec.ext
        case .unknown: return job.inputURL.pathExtension
        }
    }
}

actor AsyncSemaphore {
    private var value: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(value: Int) { self.value = value }

    func wait() async {
        if value > 0 { value -= 1; return }
        await withCheckedContinuation { c in waiters.append(c) }
    }
    func signal() {
        if let w = waiters.first {
            waiters.removeFirst()
            w.resume()
        } else {
            value += 1
        }
    }
}
