import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var queue: JobQueue
    @State private var selection: Job.ID?
    @State private var isTargeted = false

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .navigationTitle("Compressor")
        .onChange(of: queue.jobs.count) { _, _ in
            if selection == nil || !queue.jobs.contains(where: { $0.id == selection }) {
                selection = queue.jobs.first?.id
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    pickFiles()
                } label: {
                    Label("Add", systemImage: "plus")
                }
                Button {
                    queue.runAll()
                } label: {
                    Label("Compress all", systemImage: "play.fill")
                }
                .disabled(queue.jobs.isEmpty)

                Menu {
                    Picker("Save to", selection: Binding(
                        get: { queue.outputDirectory == nil },
                        set: { if $0 { queue.outputDirectory = nil } }
                    )) {
                        Text("Same folder as original").tag(true)
                        if let dir = queue.outputDirectory {
                            Text(dir.lastPathComponent).tag(false)
                        }
                    }
                    .pickerStyle(.inline)
                    Button("Choose folder…") { chooseOutputFolder() }
                    if let dir = queue.outputDirectory {
                        Button("Open \(dir.lastPathComponent) in Finder") { NSWorkspace.shared.open(dir) }
                    }
                } label: {
                    Label(queue.outputDirectory?.lastPathComponent ?? "Same folder",
                          systemImage: "folder")
                        .labelStyle(.titleAndIcon)
                }
                .help("Where compressed files are saved")

                Menu {
                    Button("Clear completed", action: queue.clearDone)
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            if queue.jobs.isEmpty {
                DropZone(isTargeted: $isTargeted) { urls in
                    queue.add(urls: urls)
                } onClick: {
                    pickFiles()
                }
            } else {
                List(selection: $selection) {
                    ForEach(queue.jobs) { job in
                        JobRow(job: job)
                            .tag(job.id)
                            .contextMenu {
                                Button("Compress") { queue.run(job) }
                                Button("Remove") { queue.remove(job) }
                                if case .done(let url, _, _, _) = job.status {
                                    Button("Reveal in Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                }
                            }
                    }
                }
                .listStyle(.sidebar)
                .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
                    handleDrop(providers)
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 280, ideal: 320)
    }

    private var detail: some View {
        Group {
            if let id = selection, let job = queue.jobs.first(where: { $0.id == id }) {
                JobDetail(job: job, queue: queue)
            } else {
                ContentUnavailableView(
                    "Drop files to compress",
                    systemImage: "square.and.arrow.down",
                    description: Text("Video, image, PDF, audio, GIF supported")
                )
            }
        }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK {
            queue.add(urls: panel.urls)
        }
    }

    private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        if panel.runModal() == .OK, let u = panel.url {
            queue.outputDirectory = u
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var urls: [URL] = []
        let group = DispatchGroup()
        for p in providers {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { u, _ in
                if let u { urls.append(u) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            queue.add(urls: urls)
        }
        return true
    }
}
