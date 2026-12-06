import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import AppKit

struct ImageEngine {
    static func compress(
        input: URL,
        output: URL,
        preset: Preset,
        progress: @escaping (Double) -> Void
    ) async throws {
        progress(0.05)

        // Thumbnail API applies EXIF orientation (pixels written upright) and resizes in one pass.
        guard let src = CGImageSourceCreateWithURL(input as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            throw EngineError.io("Cannot read image")
        }
        // ponytail: maxWidth applied to long edge after rotation approximated via width ratio
        let longEdge = max(w, h)
        let target = preset.maxWidth.map { mw -> Int in
            let upright = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 ? h : w
            return upright > mw ? Int((Double(longEdge) * Double(mw) / Double(upright)).rounded()) : longEdge
        } ?? longEdge
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: target
        ]
        guard let resized = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            throw EngineError.io("Cannot decode image")
        }
        progress(0.4)

        let outExt = preset.imageFormat.ext
        let outURL = output.deletingPathExtension().appendingPathExtension(outExt)

        switch preset.imageFormat {
        case .png:
            if let pq = Binary.pngquant.url {
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("pre_\(UUID().uuidString).png")
                try writeImage(resized, to: tmp, utType: UTType.png.identifier, quality: 1.0, stripMetadata: preset.stripMetadata)
                let q = Int(preset.quality * 60 + 30)
                let args = ["--quality=\(max(40,q-20))-\(q)", "--speed", "1", "--strip",
                            "--force", "--output", outURL.path, tmp.path]
                let code = try await ProcessRunner.run(executable: pq, args: args)
                try? FileManager.default.removeItem(at: tmp)
                if code != 0 && code != 99 {
                    throw EngineError.nonZeroExit(code, "pngquant")
                }
                if !FileManager.default.fileExists(atPath: outURL.path) {
                    try writeImage(resized, to: outURL, utType: UTType.png.identifier, quality: 1.0, stripMetadata: preset.stripMetadata)
                }
            } else {
                try writeImage(resized, to: outURL, utType: UTType.png.identifier, quality: 1.0, stripMetadata: preset.stripMetadata)
            }

        case .jpg:
            if let cjpeg = Binary.cjpeg.url {
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("pre_\(UUID().uuidString).png")
                try writeImage(resized, to: tmp, utType: UTType.png.identifier, quality: 1.0, stripMetadata: preset.stripMetadata)
                let q = Int(preset.quality * 40 + 50)
                let args = ["-quality", "\(q)", "-optimize", "-progressive",
                            "-outfile", outURL.path, tmp.path]
                let code = try await ProcessRunner.run(executable: cjpeg, args: args)
                try? FileManager.default.removeItem(at: tmp)
                if code != 0 {
                    try writeImage(resized, to: outURL, utType: UTType.jpeg.identifier, quality: preset.quality, stripMetadata: preset.stripMetadata)
                }
            } else {
                try writeImage(resized, to: outURL, utType: UTType.jpeg.identifier, quality: preset.quality, stripMetadata: preset.stripMetadata)
            }

        case .heic:
            try writeImage(resized, to: outURL, utType: UTType.heic.identifier, quality: preset.quality, stripMetadata: preset.stripMetadata)

        case .webp:
            // ImageIO supports webp on macOS 14+
            try writeImage(resized, to: outURL, utType: "org.webmproject.webp", quality: preset.quality, stripMetadata: preset.stripMetadata)

        case .avif:
            try writeImage(resized, to: outURL, utType: "public.avif", quality: preset.quality, stripMetadata: preset.stripMetadata)

        case .tiff:
            try writeImage(resized, to: outURL, utType: UTType.tiff.identifier, quality: 1.0, stripMetadata: preset.stripMetadata)
        }

        progress(1.0)
    }

    private static func writeImage(_ image: CGImage, to url: URL, utType: String, quality: Double, stripMetadata: Bool) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, utType as CFString, 1, nil) else {
            throw EngineError.io("Cannot create destination for \(utType)")
        }
        var props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        if stripMetadata {
            props[kCGImageMetadataShouldExcludeGPS] = true
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        if !CGImageDestinationFinalize(dest) {
            throw EngineError.io("Cannot finalize \(utType) — format unsupported on this macOS")
        }
    }
}
