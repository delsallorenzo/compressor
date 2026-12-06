import SwiftUI
import UniformTypeIdentifiers

struct DropZone: View {
    @Binding var isTargeted: Bool
    let onDrop: ([URL]) -> Void
    let onClick: () -> Void

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(isTargeted ? Color.accentColor : .secondary.opacity(0.5))
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(isTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
                )

            VStack(spacing: 12) {
                Image(systemName: "square.and.arrow.down.fill")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.secondary)
                Text("Drop files here")
                    .font(.title3)
                Text("Video · Image · PDF · Audio · GIF")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Button("Choose files…", action: onClick)
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 6)
            }
            .padding()
        }
        .padding(20)
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            var urls: [URL] = []
            let group = DispatchGroup()
            for p in providers {
                group.enter()
                _ = p.loadObject(ofClass: URL.self) { u, _ in
                    if let u { urls.append(u) }
                    group.leave()
                }
            }
            group.notify(queue: .main) { onDrop(urls) }
            return true
        }
    }
}
