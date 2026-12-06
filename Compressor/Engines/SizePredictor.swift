import Foundation
import ImageIO
import Quartz
import UniformTypeIdentifiers

/// Rough size predictor. Heuristic-based; not exact.
/// Returns nil if cannot estimate.
struct SizePredictor {
    static func estimate(input: URL, kind: JobKind, preset: Preset) async -> Int64? {
        switch kind {
        case .video:    return await estimateVideo(input: input, preset: preset)
        case .audio:    return await estimateAudio(input: input, preset: preset)
        case .image:    return await estimateImage(input: input, preset: preset)
        case .pdf:      return await estimatePDF(input: input, preset: preset)
        case .gif:      return await estimateGIF(input: input, preset: preset)
        case .unknown:  return nil
        }
    }

    // MARK: Video

    private static func estimateVideo(input: URL, preset: Preset) async -> Int64? {
        guard let info = await VideoInfo.probe(input: input),
              info.duration > 0 else { return nil }

        let crf = Int((1.0 - preset.quality) * 14.0 + 18.0)
        let outW = preset.maxWidth.map { min($0, info.width) } ?? info.width
        let outH = Int(Double(info.height) * Double(outW) / Double(max(info.width, 1)))
        let pixelCount = Double(outW * outH)
        let fps = Double(preset.fps ?? info.fps)

        // Heuristic: H.264 bits-per-pixel per frame as function of CRF (1080p reference).
        // Empirical curve: bpp ≈ exp(-0.13 * (CRF - 18)) * 0.10
        let bpp = exp(-0.13 * Double(crf - 18)) * 0.10
        var videoBitrate = bpp * pixelCount * fps  // bits/sec

        videoBitrate *= preset.videoCodec.sizeFactorVsH264

        let audioBitrate: Double
        switch preset.sizingMode {
        case .targetBitrate(let kbps):
            videoBitrate = Double(kbps) * 1000
            audioBitrate = 128_000
        case .targetSizeMB(let mb):
            return Int64(mb * 1024 * 1024)
        case .quality:
            audioBitrate = 128_000
        }

        let totalBits = (videoBitrate + audioBitrate) * info.duration
        return Int64(totalBits / 8)
    }

    // MARK: Audio

    private static func estimateAudio(input: URL, preset: Preset) async -> Int64? {
        guard let info = await VideoInfo.probe(input: input),
              info.duration > 0 else { return nil }
        if preset.audioCodec.lossless {
            // FLAC ~ 50% original WAV. Hard to predict from input though.
            return Int64(Double(input.fileSize) * 0.55)
        }
        let bits = Double(preset.audioBitrateKbps) * 1000 * info.duration
        return Int64(bits / 8)
    }

    // MARK: Image — actually encode at low res sample to read size

    private static func estimateImage(input: URL, preset: Preset) async -> Int64? {
        guard let src = CGImageSourceCreateWithURL(input as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }

        let originalW = cg.width
        let originalH = cg.height
        let targetW = preset.maxWidth.map { min($0, originalW) } ?? originalW
        if targetW <= 0 { return nil }

        // Sample at 1/4 of target to get speed; scale bytes back.
        let sampleW = max(64, targetW / 4)
        let sampleH = Int(Double(originalH) * Double(sampleW) / Double(originalW))
        let sample = resizeCG(cg, width: sampleW, height: sampleH)

        let utiID: CFString = {
            switch preset.imageFormat {
            case .jpg: return UTType.jpeg.identifier as CFString
            case .png: return UTType.png.identifier as CFString
            case .heic: return UTType.heic.identifier as CFString
            case .webp: return "org.webmproject.webp" as CFString
            case .avif: return "public.avif" as CFString
            case .tiff: return UTType.tiff.identifier as CFString
            }
        }()

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, utiID, 1, nil) else { return nil }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: preset.quality
        ]
        CGImageDestinationAddImage(dest, sample, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }

        // Bytes scale roughly with pixel count
        let scale = Double(targetW * Int(Double(originalH) * Double(targetW) / Double(originalW)))
                  / Double(sampleW * sampleH)
        return Int64(Double(data.length) * scale)
    }

    // MARK: PDF — rasterize first page as JPEG, multiply

    private static func estimatePDF(input: URL, preset: Preset) async -> Int64? {
        guard let doc = CGPDFDocument(input as CFURL),
              doc.numberOfPages > 0,
              let page = doc.page(at: 1) else { return nil }
        let pageCount = doc.numberOfPages
        let box = page.getBoxRect(.mediaBox)
        let dpi = CGFloat(preset.pdfDPI)
        let widthPx = max(1, Int((box.width / 72.0) * dpi))
        let heightPx = max(1, Int((box.height / 72.0) * dpi))

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let bm = CGContext(data: nil, width: widthPx, height: heightPx,
                                 bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        bm.setFillColor(CGColor.white)
        bm.fill(CGRect(x: 0, y: 0, width: widthPx, height: heightPx))
        bm.scaleBy(x: CGFloat(widthPx) / box.width, y: CGFloat(heightPx) / box.height)
        bm.drawPDFPage(page)
        guard let img = bm.makeImage() else { return nil }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [
            kCGImageDestinationLossyCompressionQuality: preset.pdfJPEGQuality
        ] as CFDictionary)
        CGImageDestinationFinalize(dest)

        // Add ~5% PDF overhead per page
        return Int64(Double(data.length) * Double(pageCount) * 1.05)
    }

    // MARK: GIF

    private static func estimateGIF(input: URL, preset: Preset) async -> Int64? {
        guard let info = await VideoInfo.probe(input: input),
              info.duration > 0 else { return nil }
        // GIF ~ very rough: bytes ≈ width × height × fps × duration × 0.05 (heuristic)
        let w = Double(preset.gifWidth)
        let h = Double(info.height) * w / Double(max(info.width, 1))
        let bytes = w * h * Double(preset.gifFps) * info.duration * 0.05
        return Int64(bytes)
    }

    // MARK: helpers

    private static func resizeCG(_ image: CGImage, width: Int, height: Int) -> CGImage {
        let cs = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage() ?? image
    }
}

private extension URL {
    var fileSize: Int {
        (try? resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
}

// MARK: - VideoInfo via ffprobe

struct VideoInfo {
    let width: Int
    let height: Int
    let fps: Int
    let duration: Double

    static func probe(input: URL) async -> VideoInfo? {
        guard let probe = Binary.ffprobe.url else { return nil }
        let pipe = Pipe()
        let p = Process()
        p.executableURL = probe
        p.arguments = [
            "-v", "error",
            "-select_streams", "v:0",
            "-show_entries", "stream=width,height,r_frame_rate:format=duration",
            "-of", "default=noprint_wrappers=1:nokey=0",
            input.path
        ]
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let s = String(data: data, encoding: .utf8) else { return nil }

        var w = 0, h = 0, fps = 30
        var dur: Double = 0
        for line in s.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let k = String(parts[0]), v = String(parts[1])
            switch k {
            case "width": w = Int(v) ?? 0
            case "height": h = Int(v) ?? 0
            case "r_frame_rate":
                let f = v.split(separator: "/")
                if f.count == 2, let a = Double(f[0]), let b = Double(f[1]), b > 0 {
                    fps = Int(a / b)
                }
            case "duration": dur = Double(v) ?? 0
            default: break
            }
        }
        if w == 0 { return nil }
        return VideoInfo(width: w, height: h, fps: fps, duration: dur)
    }
}
