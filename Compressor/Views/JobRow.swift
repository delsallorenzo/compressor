import SwiftUI

struct JobRow: View {
    @ObservedObject var job: Job

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.inputURL.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                statusLine
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var statusLine: some View {
        switch job.status {
        case .queued:
            Text("Queued · \(formatBytes(job.originalSize))")
        case .running(let p):
            HStack(spacing: 6) {
                ProgressView(value: p).controlSize(.mini)
                Text("\(Int(p * 100))%")
            }
        case .done(_, let o, let n, let kept):
            let saved = o > 0 ? Int((1 - Double(n)/Double(o)) * 100) : 0
            if kept {
                Text("Kept original · \(formatBytes(o))").foregroundStyle(.orange)
            } else {
                Text("Done · \(formatBytes(o)) → \(formatBytes(n))  (-\(saved)%)")
                    .foregroundStyle(.green)
            }
        case .failed(let m):
            Text("Failed · \(m)").foregroundStyle(.red)
        }
    }

    private var icon: String {
        switch job.kind {
        case .video: return "film"
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .gif: return "rectangle.stack.badge.play"
        case .audio: return "waveform"
        case .unknown: return "questionmark.square"
        }
    }
}

func formatBytes(_ b: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    return f.string(fromByteCount: b)
}
