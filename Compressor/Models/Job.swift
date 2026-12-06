import Foundation

enum JobKind: String {
    case video, image, pdf, gif, audio
    case unknown
}

enum JobStatus: Equatable {
    case queued
    case running(progress: Double)
    case done(outputURL: URL, originalBytes: Int64, newBytes: Int64, keptOriginal: Bool)
    case failed(String)
}

@MainActor
final class Job: Identifiable, ObservableObject {
    let id = UUID()
    let inputURL: URL
    let kind: JobKind
    @Published var status: JobStatus = .queued
    @Published var preset: Preset
    @Published var estimatedBytes: Int64? = nil
    @Published var colorProfileName: String? = nil

    init(inputURL: URL) {
        self.inputURL = inputURL
        self.kind = Job.detect(url: inputURL)
        self.preset = Preset.default(for: self.kind, ext: inputURL.pathExtension.lowercased())
    }

    static func detect(url: URL) -> JobKind {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "mp4", "mov", "mkv", "avi", "webm", "m4v": return .video
        case "gif": return .gif
        case "jpg", "jpeg", "png", "heic", "webp", "tif", "tiff", "bmp": return .image
        case "pdf": return .pdf
        case "mp3", "wav", "flac", "aac", "m4a", "ogg": return .audio
        default: return .unknown
        }
    }

    var originalSize: Int64 {
        (try? inputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) } ?? 0
    }
}

// MARK: - Preset

enum VideoCodec: String, CaseIterable, Identifiable, Codable {
    case h264 = "H.264"
    case h265 = "H.265 (HEVC)"
    case vp9  = "VP9"
    case av1  = "AV1"
    case prores = "ProRes"
    var id: String { rawValue }
    var ffmpegName: String {
        switch self {
        case .h264: return "libx264"
        case .h265: return "libx265"
        case .vp9: return "libvpx-vp9"
        case .av1: return "libaom-av1"
        case .prores: return "prores_ks"
        }
    }
    /// Relative size factor vs H.264 at same perceived quality (rough).
    var sizeFactorVsH264: Double {
        switch self {
        case .h264: return 1.0
        case .h265: return 0.55
        case .vp9: return 0.65
        case .av1: return 0.45
        case .prores: return 12.0  // intra-frame, huge
        }
    }
    var defaultContainer: VideoContainer {
        switch self {
        case .h264, .h265: return .mp4
        case .vp9: return .webm
        case .av1: return .mkv
        case .prores: return .mov
        }
    }
}

enum VideoContainer: String, CaseIterable, Identifiable, Codable {
    case mp4, mkv, mov, webm
    var id: String { rawValue }
    var ext: String { rawValue }
}

enum ImageFormat: String, CaseIterable, Identifiable, Codable {
    case jpg, png, webp, heic, avif, tiff
    var id: String { rawValue }
    var ext: String { rawValue }
    var supportsLossy: Bool {
        switch self {
        case .png, .tiff: return false
        default: return true
        }
    }
}

enum PDFMode: String, CaseIterable, Identifiable, Codable {
    case lossless = "Lossless"
    case compress = "Compress"
    case rasterize = "Rasterize"
    var id: String { rawValue }
    var explanation: String {
        switch self {
        case .lossless: return "Rewrite PDF preserving everything. Strips orphan objects only. No quality loss."
        case .compress: return "Ghostscript pipeline: downsample raster images, strip embedded thumbnails / Illustrator editing data. Vectors and text untouched."
        case .rasterize: return "Render each page to JPEG at chosen DPI. Smaller for image-heavy scans, MUCH BIGGER for vector PDFs (Illustrator/InDesign). Lossy."
        }
    }
}

enum PDFCompressLevel: String, CaseIterable, Identifiable, Codable {
    case screen   = "Screen (72 dpi)"
    case ebook    = "eBook (150 dpi)"
    case printer  = "Printer (300 dpi)"
    case prepress = "Prepress (300 dpi, preserve colors)"
    var id: String { rawValue }
    var gsSetting: String {
        switch self {
        case .screen: return "/screen"
        case .ebook: return "/ebook"
        case .printer: return "/printer"
        case .prepress: return "/prepress"
        }
    }
}

enum AudioChannels: String, CaseIterable, Identifiable, Codable {
    case keep = "Keep", mono = "Mono", stereo = "Stereo"
    var id: String { rawValue }
    var ffmpegAC: Int? {
        switch self {
        case .keep: return nil
        case .mono: return 1
        case .stereo: return 2
        }
    }
}

enum AudioSampleRate: String, CaseIterable, Identifiable, Codable {
    case keep = "Keep", r44k = "44.1 kHz", r48k = "48 kHz", r96k = "96 kHz"
    var id: String { rawValue }
    var hz: Int? {
        switch self {
        case .keep: return nil
        case .r44k: return 44100
        case .r48k: return 48000
        case .r96k: return 96000
        }
    }
}

enum AudioCodec: String, CaseIterable, Identifiable, Codable {
    case aac = "AAC (m4a)"
    case mp3 = "MP3"
    case opus = "Opus"
    case vorbis = "Vorbis (ogg)"
    case flac = "FLAC"
    var id: String { rawValue }
    var ffmpegName: String {
        switch self {
        case .aac: return "aac"
        case .mp3: return "libmp3lame"
        case .opus: return "libopus"
        case .vorbis: return "libvorbis"
        case .flac: return "flac"
        }
    }
    var ext: String {
        switch self {
        case .aac: return "m4a"
        case .mp3: return "mp3"
        case .opus: return "opus"
        case .vorbis: return "ogg"
        case .flac: return "flac"
        }
    }
    var lossless: Bool { self == .flac }
}

struct Preset: Equatable, Codable {
    /// Built-in levels; each adapts to file kind via `applyLevel`.
    static let levels = ["Light", "Balanced", "Strong"]

    enum SizingMode: Equatable, Codable {
        case quality            // CRF / Q-based
        case targetSizeMB(Double) // tries to hit MB
        case targetBitrate(Int) // kbps for video/audio
    }

    var name: String = "Balanced"   // level or user preset name
    var quality: Double = 0.7      // 0..1
    var maxWidth: Int? = nil       // nil = no resize (default)
    var stripMetadata: Bool = false
    var skipIfLarger: Bool = true
    var deleteSourceOnSuccess: Bool = true

    // Video / GIF
    var videoCodec: VideoCodec = .h264
    var videoContainer: VideoContainer = .mp4
    var sizingMode: SizingMode = .quality
    var fps: Int? = nil  // nil = source fps
    var twoPass: Bool = false   // 2-pass for accurate target size

    // GIF specific
    var gifFps: Int = 18
    var gifWidth: Int = 720

    // Image
    var imageFormat: ImageFormat = .jpg

    // PDF
    var pdfMode: PDFMode = .compress
    var pdfDPI: Int = 144   // custom, 1...2400
    var pdfJPEGQuality: Double = 0.85
    var pdfCompressLevel: PDFCompressLevel = .ebook
    var pdfPreserveColors: Bool = true     // gs: LeaveColorUnchanged vs convert

    // Audio (video + audio jobs)
    var audioCodec: AudioCodec = .aac
    var audioBitrateKbps: Int = 128
    var audioChannels: AudioChannels = .keep      // mono / stereo / keep
    var audioSampleRate: AudioSampleRate = .keep
    var loudnessNormalize: Bool = false
    var loudnessTargetLUFS: Double = -16          // -23 broadcast, -16 streaming
    var dropAudio: Bool = false                   // video without audio

    static func `default`(for kind: JobKind, ext: String) -> Preset {
        var p = Preset()
        if kind == .image { p.imageFormat = ImageFormat(rawValue: ext == "jpeg" ? "jpg" : ext) ?? .jpg }
        p.applyLevel("Balanced", kind: kind)
        return p
    }

    /// Light = barely touched, Balanced = good default, Strong = smallest.
    mutating func applyLevel(_ level: String, kind: JobKind) {
        guard let i = Preset.levels.firstIndex(of: level) else { return }
        name = level
        func pick<T>(_ v: [T]) -> T { v[i] }
        quality = pick([0.88, 0.7, 0.5])
        switch kind {
        case .video:
            audioBitrateKbps = pick([192, 128, 96])
        case .image:
            break // resize is opt-in, levels change quality only
        case .gif:
            gifWidth = pick([960, 720, 480])
            gifFps = pick([24, 18, 12])
        case .pdf:
            pdfDPI = pick([200, 144, 96])
            pdfJPEGQuality = pick([0.85, 0.7, 0.5])
            pdfCompressLevel = pick([.printer, .ebook, .screen])
        case .audio:
            audioBitrateKbps = pick([192, 128, 96])
        case .unknown: break
        }
    }

    var outputExtension: String {
        // Used by JobQueue to pick final filename
        ""  // overridden per-kind in JobQueue
    }
}
