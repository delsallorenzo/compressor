import Foundation

enum Binary: String {
    case ffmpeg, ffprobe, gifski, pngquant, cjpeg, gs

    var url: URL? {
        // 1. Bundle Resources/bin
        if let bundled = Bundle.main.url(forResource: rawValue, withExtension: nil, subdirectory: "bin") {
            return bundled
        }
        // 2. Common system paths (dev mode)
        let paths = [
            "/opt/homebrew/bin/\(rawValue)",
            "/usr/local/bin/\(rawValue)",
            "/usr/bin/\(rawValue)"
        ]
        for p in paths where FileManager.default.isExecutableFile(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        return nil
    }

    var available: Bool { url != nil }
}
