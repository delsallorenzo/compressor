import Foundation

final class LineBuffer: @unchecked Sendable {
    private var buf = ""
    private let lock = NSLock()
    func append(_ s: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        buf += s
        var out: [String] = []
        while let nl = buf.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            let line = String(buf[..<nl])
            buf.removeSubrange(...nl)
            if !line.isEmpty { out.append(line) }
        }
        return out
    }
}

final class StderrTail: @unchecked Sendable {
    private var lines: [String] = []
    private let lock = NSLock()
    let max: Int
    init(max: Int = 40) { self.max = max }
    func append(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        lines.append(line)
        if lines.count > max { lines.removeFirst(lines.count - max) }
    }
    func snapshot() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return lines
    }
}

struct ProcessResult {
    let exitCode: Int32
    let stderrTail: [String]
    var stderrText: String { stderrTail.joined(separator: "\n") }
}

struct ProcessRunner {
    @discardableResult
    static func run(
        executable: URL,
        args: [String],
        onStderrLine: ((String) -> Void)? = nil
    ) async throws -> Int32 {
        let r = try await runDetailed(executable: executable, args: args, onStderrLine: onStderrLine)
        return r.exitCode
    }

    static func runDetailed(
        executable: URL,
        args: [String],
        onStderrLine: ((String) -> Void)? = nil
    ) async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = executable
            p.arguments = args

            let errPipe = Pipe()
            let outPipe = Pipe()
            p.standardError = errPipe
            p.standardOutput = outPipe

            let buffer = LineBuffer()
            let tail = StderrTail()
            errPipe.fileHandleForReading.readabilityHandler = { fh in
                let data = fh.availableData
                if data.isEmpty { return }
                if let s = String(data: data, encoding: .utf8) {
                    for line in buffer.append(s) {
                        tail.append(line)
                        onStderrLine?(line)
                    }
                }
            }

            p.terminationHandler = { proc in
                errPipe.fileHandleForReading.readabilityHandler = nil
                cont.resume(returning: ProcessResult(exitCode: proc.terminationStatus, stderrTail: tail.snapshot()))
            }

            do {
                try p.run()
            } catch {
                cont.resume(throwing: error)
            }
        }
    }
}
