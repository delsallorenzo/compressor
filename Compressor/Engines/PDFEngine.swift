import Foundation
import Quartz
import PDFKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct PDFEngine {
    static func compress(
        input: URL,
        output: URL,
        preset: Preset,
        progress: @escaping (Double) -> Void
    ) async throws {
        switch preset.pdfMode {
        case .lossless:
            try await losslessRewrite(input: input, output: output, progress: progress)
        case .compress:
            try await compressViaGhostscript(input: input, output: output, preset: preset, progress: progress)
        case .rasterize:
            try await rasterize(input: input, output: output, preset: preset, progress: progress)
        }
    }

    // MARK: ghostscript pipeline — real compression for AI / InDesign PDFs

    private static func compressViaGhostscript(
        input: URL, output: URL, preset: Preset,
        progress: @escaping (Double) -> Void
    ) async throws {
        guard let gs = Binary.gs.url else {
            throw EngineError.binaryMissing("ghostscript (gs). Install: brew install ghostscript, then rebuild.")
        }
        progress(0.05)

        let dpi = max(36, min(2400, preset.pdfDPI))
        let dpiThreshold = Int(Double(dpi) * 1.5)

        var args: [String] = [
            "-sDEVICE=pdfwrite",
            "-dCompatibilityLevel=1.5",
            "-dPDFSETTINGS=\(preset.pdfCompressLevel.gsSetting)",
            "-dNOPAUSE", "-dQUIET", "-dBATCH",
            "-dDetectDuplicateImages=true",
            "-dCompressFonts=true",
            "-dSubsetFonts=true",
            // Image downsampling
            "-dDownsampleColorImages=true",
            "-dColorImageDownsampleType=/Bicubic",
            "-dColorImageResolution=\(dpi)",
            "-dColorImageDownsampleThreshold=1.5",
            "-dDownsampleGrayImages=true",
            "-dGrayImageDownsampleType=/Bicubic",
            "-dGrayImageResolution=\(dpi)",
            "-dGrayImageDownsampleThreshold=1.5",
            "-dDownsampleMonoImages=true",
            "-dMonoImageDownsampleType=/Bicubic",
            "-dMonoImageResolution=\(max(dpi * 2, dpiThreshold))",
            "-dMonoImageDownsampleThreshold=1.5",
        ]

        if preset.pdfPreserveColors {
            // Keep CMYK as CMYK, sRGB as sRGB — no conversion
            args += ["-dColorConversionStrategy=/LeaveColorUnchanged"]
        } else {
            args += ["-dColorConversionStrategy=/sRGB"]
        }

        // Strip Illustrator editing data (AIPrivateData* keys) and editing previews.
        // gs drops these by default with pdfwrite — explicit safety flags:
        args += [
            "-dDiscardDocumentStruct=false",  // keep accessibility
            "-dPreserveAnnots=true",
            "-dPreserveMarkedContent=true"
        ]

        args += [
            "-sOutputFile=\(output.path)",
            input.path
        ]

        // gs prints "Page N" lines on stderr/stdout — use to estimate progress.
        let result = try await ProcessRunner.runDetailed(executable: gs, args: args) { line in
            if let r = line.range(of: #"Page (\d+)"#, options: .regularExpression),
               let n = Int(line[r].replacingOccurrences(of: "Page ", with: "")) {
                // No total page count known here cheaply — fake progress curve
                let p = min(0.95, 0.1 + Double(n) * 0.05)
                progress(p)
            }
        }
        if result.exitCode != 0 {
            let tail = result.stderrTail.suffix(10).joined(separator: " | ")
            throw EngineError.io("ghostscript exited \(result.exitCode): \(tail)")
        }
        progress(1.0)
    }

    // MARK: lossless

    private static func losslessRewrite(input: URL, output: URL, progress: @escaping (Double) -> Void) async throws {
        progress(0.1)
        guard let doc = PDFDocument(url: input) else {
            throw EngineError.io("Cannot open PDF (PDFKit)")
        }
        let ok = doc.write(to: output)
        if !ok {
            if FileManager.default.fileExists(atPath: output.path) {
                try? FileManager.default.removeItem(at: output)
            }
            try FileManager.default.copyItem(at: input, to: output)
        }
        progress(1.0)
    }

    // MARK: rasterize

    private static func rasterize(
        input: URL, output: URL, preset: Preset,
        progress: @escaping (Double) -> Void
    ) async throws {
        guard let doc = CGPDFDocument(input as CFURL) else {
            throw EngineError.io("Cannot open PDF")
        }
        let pageCount = doc.numberOfPages
        guard pageCount > 0 else { throw EngineError.io("Empty PDF") }

        let dpi = CGFloat(max(1, min(2400, preset.pdfDPI)))
        let jpegQ = CGFloat(preset.pdfJPEGQuality)

        let info = detectColorInfo(doc: doc)
        let colorSpace = info.colorSpace
        let isCMYK = colorSpace.model == .cmyk
        let isGray = colorSpace.model == .monochrome

        guard let firstPage = doc.page(at: 1) else { throw EngineError.io("No first page") }
        var mediaBox = firstPage.getBoxRect(.mediaBox)

        var meta: [AnyHashable: Any] = [:]
        if !preset.stripMetadata {
            meta[kCGPDFContextCreator as String] = "Compressor"
        }

        guard let ctx = CGContext(output as CFURL, mediaBox: &mediaBox, meta as CFDictionary) else {
            throw EngineError.io("Cannot create PDF context")
        }

        for i in 1...pageCount {
            guard let page = doc.page(at: i) else { continue }
            let box = page.getBoxRect(.mediaBox)
            let widthPx = max(1, Int((box.width / 72.0) * dpi))
            let heightPx = max(1, Int((box.height / 72.0) * dpi))

            // CMYK / Gray contexts do not allow alpha. RGB uses premultipliedLast.
            let bitmapInfo: UInt32
            if isCMYK || isGray {
                bitmapInfo = CGImageAlphaInfo.none.rawValue
            } else {
                bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
            }

            guard let bm = CGContext(
                data: nil, width: widthPx, height: heightPx,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                // Fallback to RGB if CMYK context creation fails for this combo
                guard let fallback = CGContext(
                    data: nil, width: widthPx, height: heightPx,
                    bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { continue }
                drawAndAppend(page: page, bm: fallback, box: box,
                              widthPx: widthPx, heightPx: heightPx,
                              ctx: ctx, jpegQ: jpegQ, fillWhite: true)
                continue
            }

            if !isCMYK {
                bm.setFillColor(CGColor(gray: 1, alpha: 1))
                bm.fill(CGRect(x: 0, y: 0, width: widthPx, height: heightPx))
            }
            // For CMYK, the background defaults to "white" = 0,0,0,0 — fine, no fill needed.

            bm.interpolationQuality = .high
            bm.scaleBy(x: CGFloat(widthPx) / box.width, y: CGFloat(heightPx) / box.height)
            bm.drawPDFPage(page)

            drawAndAppend(page: page, bm: bm, box: box,
                          widthPx: widthPx, heightPx: heightPx,
                          ctx: ctx, jpegQ: jpegQ, fillWhite: false)

            await MainActor.run { progress(Double(i) / Double(pageCount)) }
        }

        ctx.closePDF()
        progress(1.0)
    }

    private static func drawAndAppend(
        page: CGPDFPage, bm: CGContext, box: CGRect,
        widthPx: Int, heightPx: Int,
        ctx: CGContext, jpegQ: CGFloat, fillWhite: Bool
    ) {
        guard let rendered = bm.makeImage() else { return }

        let jpegData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            jpegData, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return }
        CGImageDestinationAddImage(dest, rendered, [
            kCGImageDestinationLossyCompressionQuality: jpegQ
        ] as CFDictionary)
        CGImageDestinationFinalize(dest)

        guard let src = CGImageSourceCreateWithData(jpegData, nil),
              let recoded = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }

        ctx.beginPDFPage([
            kCGPDFContextMediaBox: NSValue(rect: NSRect(x: box.minX, y: box.minY, width: box.width, height: box.height))
        ] as CFDictionary)
        ctx.draw(recoded, in: box)
        ctx.endPDFPage()
    }

    // MARK: color profile detection

    struct ColorInfo {
        let colorSpace: CGColorSpace
        let label: String
    }

    static func colorProfileName(input: URL) -> String? {
        guard let doc = CGPDFDocument(input as CFURL) else { return nil }
        return detectColorInfo(doc: doc).label
    }

    static func detectColorInfo(doc: CGPDFDocument) -> ColorInfo {
        // 1. /Root/OutputIntents (strongest signal for CMYK print PDFs)
        if let info = readOutputIntents(doc) { return info }
        // 2. Walk first page /Resources/ColorSpace
        if let info = scanPageColorSpaces(doc) { return info }
        // 3. Fallback render sample
        if let cs = renderSampleColorSpace(doc) {
            return ColorInfo(colorSpace: cs, label: prettyName(cs))
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return ColorInfo(colorSpace: srgb, label: "sRGB")
    }

    // /Root/OutputIntents → array of dicts. Each may carry DestOutputProfile (ICC stream)
    // and OutputConditionIdentifier (e.g. "FOGRA39", "U.S. Web Coated (SWOP) v2").
    private static func readOutputIntents(_ doc: CGPDFDocument) -> ColorInfo? {
        guard let catalog = doc.catalog else { return nil }
        var intentsArr: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(catalog, "OutputIntents", &intentsArr),
              let intents = intentsArr else { return nil }
        let count = CGPDFArrayGetCount(intents)
        guard count > 0 else { return nil }

        var intent: CGPDFDictionaryRef?
        guard CGPDFArrayGetDictionary(intents, 0, &intent),
              let intentDict = intent else { return nil }

        // Identifier string
        var identifier = "Output intent"
        if let s = pdfString(intentDict, key: "OutputConditionIdentifier") {
            identifier = s
        } else if let s = pdfString(intentDict, key: "Info") {
            identifier = s
        }

        // Try the embedded ICC profile
        var streamRef: CGPDFStreamRef?
        if CGPDFDictionaryGetStream(intentDict, "DestOutputProfile", &streamRef),
           let stream = streamRef,
           let data = copyStreamData(stream) {
            if let cs = CGColorSpace(iccData: data as CFData) {
                let model = colorModelLabel(cs.model)
                return ColorInfo(colorSpace: cs, label: "\(identifier) (\(model))")
            }
        }

        // No ICC stream — infer from identifier
        let lower = identifier.lowercased()
        if lower.contains("cmyk") || lower.contains("fogra") || lower.contains("swop")
            || lower.contains("japan") || lower.contains("coated") || lower.contains("uncoated") {
            return ColorInfo(colorSpace: CGColorSpaceCreateDeviceCMYK(),
                             label: "\(identifier) (CMYK)")
        }
        if lower.contains("gray") || lower.contains("grey") {
            return ColorInfo(colorSpace: CGColorSpaceCreateDeviceGray(),
                             label: "\(identifier) (Gray)")
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return ColorInfo(colorSpace: srgb, label: "\(identifier) (RGB)")
    }

    // Walk page 1 /Resources/ColorSpace dict — pick CMYK > RGB > Gray.
    private static func scanPageColorSpaces(_ doc: CGPDFDocument) -> ColorInfo? {
        guard let page = doc.page(at: 1) else { return nil }
        guard let pageDict = page.dictionary else { return nil }

        var resourcesRef: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(pageDict, "Resources", &resourcesRef),
              let resources = resourcesRef else { return nil }

        var foundCMYK: CGColorSpace?
        var foundRGB: CGColorSpace?
        var foundGray: CGColorSpace?

        // /ColorSpace dict
        var csDictRef: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(resources, "ColorSpace", &csDictRef),
           let csDict = csDictRef {
            CGPDFDictionaryApplyBlock(csDict, { _, value, _ in
                if let cs = parseColorSpaceObject(value) {
                    switch cs.model {
                    case .cmyk: if foundCMYK == nil { foundCMYK = cs }
                    case .rgb:  if foundRGB == nil  { foundRGB  = cs }
                    case .monochrome: if foundGray == nil { foundGray = cs }
                    default: break
                    }
                }
                return true
            }, nil)
        }

        // Also scan XObject images for color space (common location).
        var xobjDictRef: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(resources, "XObject", &xobjDictRef),
           let xobjDict = xobjDictRef {
            CGPDFDictionaryApplyBlock(xobjDict, { _, value, _ in
                var stream: CGPDFStreamRef?
                if CGPDFObjectGetValue(value, .stream, &stream),
                   let s = stream,
                   let d = CGPDFStreamGetDictionary(s) {
                    var subtype: UnsafePointer<CChar>?
                    if CGPDFDictionaryGetName(d, "Subtype", &subtype),
                       let st = subtype, String(cString: st) == "Image" {
                        var csObj: CGPDFObjectRef?
                        if CGPDFDictionaryGetObject(d, "ColorSpace", &csObj),
                           let obj = csObj,
                           let cs = parseColorSpaceObject(obj) {
                            switch cs.model {
                            case .cmyk: if foundCMYK == nil { foundCMYK = cs }
                            case .rgb:  if foundRGB == nil  { foundRGB  = cs }
                            case .monochrome: if foundGray == nil { foundGray = cs }
                            default: break
                            }
                        }
                    }
                }
                return true
            }, nil)
        }

        if let cs = foundCMYK { return ColorInfo(colorSpace: cs, label: prettyName(cs)) }
        if let cs = foundRGB  { return ColorInfo(colorSpace: cs, label: prettyName(cs)) }
        if let cs = foundGray { return ColorInfo(colorSpace: cs, label: prettyName(cs)) }
        return nil
    }

    /// Parses a PDF color space object (name like /DeviceCMYK, or array like [/ICCBased <stream>]).
    private static func parseColorSpaceObject(_ obj: CGPDFObjectRef) -> CGColorSpace? {
        // Try name
        var name: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(obj, .name, &name), let n = name {
            switch String(cString: n) {
            case "DeviceCMYK": return CGColorSpaceCreateDeviceCMYK()
            case "DeviceRGB":  return CGColorSpaceCreateDeviceRGB()
            case "DeviceGray": return CGColorSpaceCreateDeviceGray()
            default: return nil
            }
        }
        // Try array
        var arrRef: CGPDFArrayRef?
        if CGPDFObjectGetValue(obj, .array, &arrRef), let arr = arrRef {
            let count = CGPDFArrayGetCount(arr)
            guard count >= 1 else { return nil }
            var firstName: UnsafePointer<CChar>?
            guard CGPDFArrayGetName(arr, 0, &firstName), let fn = firstName else { return nil }
            let kind = String(cString: fn)
            switch kind {
            case "ICCBased":
                if count >= 2 {
                    var stream: CGPDFStreamRef?
                    if CGPDFArrayGetStream(arr, 1, &stream),
                       let s = stream,
                       let data = copyStreamData(s) {
                        if let cs = CGColorSpace(iccData: data as CFData) {
                            return cs
                        }
                        // Fall back via /N component count
                        if let sd = CGPDFStreamGetDictionary(s) {
                            var n: CGPDFInteger = 0
                            if CGPDFDictionaryGetInteger(sd, "N", &n) {
                                switch n {
                                case 4: return CGColorSpaceCreateDeviceCMYK()
                                case 3: return CGColorSpaceCreateDeviceRGB()
                                case 1: return CGColorSpaceCreateDeviceGray()
                                default: break
                                }
                            }
                        }
                    }
                }
            case "CalRGB":  return CGColorSpaceCreateDeviceRGB()
            case "CalGray": return CGColorSpaceCreateDeviceGray()
            case "Lab":     return CGColorSpace(name: CGColorSpace.genericLab)
            case "DeviceN", "Separation":
                // Print color spaces — alternate to CMYK most often.
                return CGColorSpaceCreateDeviceCMYK()
            default: return nil
            }
        }
        return nil
    }

    private static func renderSampleColorSpace(_ doc: CGPDFDocument) -> CGColorSpace? {
        guard let page = doc.page(at: 1) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let bm = CGContext(
            data: nil, width: 64, height: 64,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        bm.scaleBy(x: 64.0 / box.width, y: 64.0 / box.height)
        bm.drawPDFPage(page)
        return bm.makeImage()?.colorSpace
    }

    // MARK: helpers

    private static func copyStreamData(_ stream: CGPDFStreamRef) -> Data? {
        var fmt = CGPDFDataFormat.raw
        guard let d = CGPDFStreamCopyData(stream, &fmt) else { return nil }
        return d as Data
    }

    private static func pdfString(_ dict: CGPDFDictionaryRef, key: String) -> String? {
        var ref: CGPDFStringRef?
        if CGPDFDictionaryGetString(dict, key, &ref),
           let r = ref,
           let s = CGPDFStringCopyTextString(r) {
            return s as String
        }
        return nil
    }

    private static func colorModelLabel(_ m: CGColorSpaceModel) -> String {
        switch m {
        case .cmyk: return "CMYK"
        case .rgb:  return "RGB"
        case .monochrome: return "Gray"
        case .lab: return "Lab"
        case .deviceN: return "DeviceN"
        case .indexed: return "Indexed"
        case .pattern: return "Pattern"
        case .XYZ: return "XYZ"
        case .unknown: return "Unknown"
        @unknown default: return "Unknown"
        }
    }

    private static func prettyName(_ cs: CGColorSpace) -> String {
        let modelLabel = colorModelLabel(cs.model)
        if let n = cs.name as String? {
            let cleaned = n
                .replacingOccurrences(of: "kCGColorSpace", with: "")
                .replacingOccurrences(of: "GenericGray", with: "Generic Gray")
                .replacingOccurrences(of: "DisplayP3", with: "Display P3")
                .replacingOccurrences(of: "SRGB", with: "sRGB")
                .replacingOccurrences(of: "GenericCMYK", with: "Generic CMYK")
            return "\(cleaned) (\(modelLabel))"
        }
        // ICC profile w/o name — try description tag
        if let desc = cs.copyICCProfileDescription() as String? {
            return "\(desc) (\(modelLabel))"
        }
        return "ICC (\(modelLabel))"
    }
}

private extension CGColorSpace {
    func copyICCProfileDescription() -> CFString? {
        // CGColorSpaceCopyICCProfile + parse 'desc' tag is heavy.
        // CoreGraphics also exposes CGColorSpaceCopyName which we already used.
        // Return nil if no name; pretty label falls back to model.
        return nil
    }
}
