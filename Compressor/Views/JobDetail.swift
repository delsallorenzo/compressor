import SwiftUI
import QuickLookThumbnailing
import AppKit

struct JobDetail: View {
    @ObservedObject var job: Job
    @ObservedObject var queue: JobQueue
    @State private var thumb: NSImage?
    @State private var refreshTask: Task<Void, Never>?
    /// User presets, JSON [kind: [Preset]]. ponytail: UserDefaults blob; if Preset gains fields, old blobs fail to decode (add decodeIfPresent then).
    @AppStorage("userPresets") private var userPresetsData = Data()
    @State private var showSavePreset = false
    @State private var newPresetName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                Divider()
                presetTargetRow
                Divider()
                kindSpecificControls
                Divider()
                commonControls
                Divider()
                actions
                if case .done(let url, let o, let n, let kept) = job.status {
                    resultBlock(url: url, original: o, new: n, keptOriginal: kept)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: job.inputURL) { await loadThumb() }
        .onChange(of: job.preset) { _, _ in scheduleEstimate() }
    }

    // MARK: header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            Group {
                if let thumb {
                    Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit)
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                }
            }
            .frame(width: 140, height: 100)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                Text(job.inputURL.lastPathComponent).font(.title2).bold().lineLimit(2)
                Text(job.inputURL.path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 12) {
                    Label(formatBytes(job.originalSize), systemImage: "doc")
                    if let est = job.estimatedBytes {
                        let saved = job.originalSize > 0 ? Int((1 - Double(est)/Double(job.originalSize)) * 100) : 0
                        Label("≈ \(formatBytes(est)) (\(saved >= 0 ? "-" : "+")\(abs(saved))%)",
                              systemImage: "chart.bar")
                            .foregroundStyle(saved > 0 ? .green : .orange)
                    } else {
                        Label("estimating…", systemImage: "hourglass").foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    // MARK: target preset

    private var userPresets: [String: [Preset]] {
        get { (try? JSONDecoder().decode([String: [Preset]].self, from: userPresetsData)) ?? [:] }
        nonmutating set { userPresetsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }
    private var myPresets: [Preset] { userPresets[job.kind.rawValue] ?? [] }
    private var isUserPreset: Bool { myPresets.contains { $0.name == job.preset.name } }

    private var presetTargetRow: some View {
        HStack {
            Picker("Preset", selection: Binding(
                get: { Preset.levels.contains(job.preset.name) ? job.preset.name : "" },
                set: { job.preset.applyLevel($0, kind: job.kind) }
            )) {
                ForEach(Preset.levels, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.segmented)

            Menu(isUserPreset ? job.preset.name : "My presets") {
                ForEach(myPresets, id: \.name) { p in
                    Button(p.name) { job.preset = p }
                }
                if !myPresets.isEmpty { Divider() }
                Button("Save current as…") {
                    newPresetName = isUserPreset ? job.preset.name : ""
                    showSavePreset = true
                }
                if isUserPreset {
                    Button("Delete “\(job.preset.name)”", role: .destructive) {
                        userPresets[job.kind.rawValue]?.removeAll { $0.name == job.preset.name }
                        job.preset.applyLevel("Balanced", kind: job.kind)
                    }
                }
            }
            .fixedSize()
        }
        .alert("Save preset for \(job.kind.rawValue) files", isPresented: $showSavePreset) {
            TextField("Name", text: $newPresetName)
            Button("Save") { savePreset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Same name overwrites the existing preset.")
        }
    }

    private func savePreset() {
        let name = newPresetName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !Preset.levels.contains(name) else { return }
        var p = job.preset
        p.name = name
        var all = userPresets
        all[job.kind.rawValue, default: []].removeAll { $0.name == name }
        all[job.kind.rawValue, default: []].append(p)
        userPresets = all
        job.preset = p
    }

    // MARK: kind-specific controls

    @ViewBuilder
    private var kindSpecificControls: some View {
        switch job.kind {
        case .video: videoControls
        case .gif:   gifControls
        case .image: imageControls
        case .pdf:   pdfControls
        case .audio: audioControls
        case .unknown: EmptyView()
        }
    }

    private var videoControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Codec", selection: $job.preset.videoCodec) {
                    ForEach(VideoCodec.allCases) { Text($0.rawValue).tag($0) }
                }
                .frame(maxWidth: 220)
                .onChange(of: job.preset.videoCodec) { _, c in
                    job.preset.videoContainer = c.defaultContainer
                }
                Picker("Container", selection: $job.preset.videoContainer) {
                    ForEach(VideoContainer.allCases) { Text(".\($0.ext)").tag($0) }
                }
                .frame(maxWidth: 180)
            }

            sizingPicker

            switch job.preset.sizingMode {
            case .quality:
                qualitySlider
            case .targetBitrate(let kbps):
                Stepper(value: Binding(
                    get: { kbps },
                    set: { job.preset.sizingMode = .targetBitrate($0) }
                ), in: 100...50_000, step: 100) {
                    Text("Bitrate: \(kbps) kbps")
                }
            case .targetSizeMB(let mb):
                HStack {
                    Text("Target size")
                    Slider(value: Binding(
                        get: { mb },
                        set: { job.preset.sizingMode = .targetSizeMB($0) }
                    ), in: 1...500)
                    Text("\(Int(mb)) MB").monospacedDigit().frame(width: 64, alignment: .trailing)
                }
            }

            HStack {
                Toggle(isOn: Binding(
                    get: { job.preset.fps != nil },
                    set: { on in job.preset.fps = on ? (job.preset.fps ?? 30) : nil }
                )) { Text("Custom FPS") }
                if let _ = job.preset.fps {
                    Stepper(value: Binding(
                        get: { job.preset.fps ?? 30 },
                        set: { job.preset.fps = $0 }
                    ), in: 5...120) {
                        Text("\(job.preset.fps ?? 30) fps")
                    }
                }
                Toggle("2-pass", isOn: $job.preset.twoPass)
                    .help("Slower, but accurate target size/bitrate")
            }
            resizeRow

            audioSection
        }
    }

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Audio").font(.headline)
                Spacer()
                Toggle("Drop audio", isOn: $job.preset.dropAudio)
                    .toggleStyle(.switch)
            }
            if !job.preset.dropAudio {
                HStack {
                    Picker("Channels", selection: $job.preset.audioChannels) {
                        ForEach(AudioChannels.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .frame(maxWidth: 200)
                    Picker("Sample rate", selection: $job.preset.audioSampleRate) {
                        ForEach(AudioSampleRate.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .frame(maxWidth: 200)
                }
                HStack {
                    Text("Bitrate")
                    Slider(value: Binding(
                        get: { Double(job.preset.audioBitrateKbps) },
                        set: { job.preset.audioBitrateKbps = Int($0) }
                    ), in: 32...320, step: 8)
                    Text("\(job.preset.audioBitrateKbps) kbps").monospacedDigit()
                        .frame(width: 80, alignment: .trailing)
                }
                HStack {
                    Toggle("Normalize loudness", isOn: $job.preset.loudnessNormalize)
                    if job.preset.loudnessNormalize {
                        Picker("Target", selection: $job.preset.loudnessTargetLUFS) {
                            Text("-23 LUFS (broadcast)").tag(-23.0)
                            Text("-16 LUFS (streaming)").tag(-16.0)
                            Text("-14 LUFS (loud)").tag(-14.0)
                        }
                        .frame(maxWidth: 220)
                    }
                }
            }
        }
        .padding(.top, 6)
    }

    private var gifControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Stepper(value: $job.preset.gifFps, in: 5...30) { Text("FPS: \(job.preset.gifFps)") }
                Stepper(value: $job.preset.gifWidth, in: 120...1920, step: 40) {
                    Text("Width: \(job.preset.gifWidth) px")
                }
            }
            qualitySlider
        }
    }

    private var imageControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Format", selection: $job.preset.imageFormat) {
                ForEach(ImageFormat.allCases) { Text(".\($0.ext)").tag($0) }
            }
            .pickerStyle(.segmented)

            if job.preset.imageFormat.supportsLossy {
                qualitySlider
            } else {
                Text("Lossless format — quality slider ignored")
                    .font(.caption).foregroundStyle(.secondary)
            }

            resizeRow
        }
    }

    private var pdfControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let prof = job.colorProfileName {
                HStack(spacing: 6) {
                    Image(systemName: "paintpalette")
                    Text("Color profile:").foregroundStyle(.secondary)
                    Text(prof).bold()
                }
                .font(.callout)
            }

            Picker("Mode", selection: $job.preset.pdfMode) {
                ForEach(PDFMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            Text(job.preset.pdfMode.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)

            if job.preset.pdfMode == .compress {
                if !Binary.gs.available {
                    Label("Ghostscript not found. Install: brew install ghostscript",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                }
                Picker("Quality preset", selection: $job.preset.pdfCompressLevel) {
                    ForEach(PDFCompressLevel.allCases) { Text($0.rawValue).tag($0) }
                }
                HStack {
                    Text("Image DPI cap")
                    TextField("", value: Binding(
                        get: { job.preset.pdfDPI },
                        set: { job.preset.pdfDPI = max(36, min(2400, $0)) }
                    ), format: .number)
                    .frame(width: 80)
                    .textFieldStyle(.roundedBorder)
                    Stepper("", value: $job.preset.pdfDPI, in: 36...2400, step: 12)
                        .labelsHidden()
                    Spacer()
                    Menu("Presets") {
                        Button("72 (screen)")  { job.preset.pdfDPI = 72 }
                        Button("96")           { job.preset.pdfDPI = 96 }
                        Button("150 (ebook)")  { job.preset.pdfDPI = 150 }
                        Button("200")          { job.preset.pdfDPI = 200 }
                        Button("300 (print)")  { job.preset.pdfDPI = 300 }
                        Button("600")          { job.preset.pdfDPI = 600 }
                        Button("1000")         { job.preset.pdfDPI = 1000 }
                    }
                    .frame(maxWidth: 100)
                }
                Toggle("Preserve original colors (keep CMYK as CMYK)",
                       isOn: $job.preset.pdfPreserveColors)
            }

            if job.preset.pdfMode == .rasterize {
                HStack {
                    Text("DPI")
                    TextField("", value: Binding(
                        get: { job.preset.pdfDPI },
                        set: { job.preset.pdfDPI = max(1, min(2400, $0)) }
                    ), format: .number)
                    .frame(width: 80)
                    .textFieldStyle(.roundedBorder)
                    Stepper("", value: $job.preset.pdfDPI, in: 1...2400, step: 12)
                        .labelsHidden()
                    Spacer()
                    Menu("Presets") {
                        Button("72 (screen)")  { job.preset.pdfDPI = 72 }
                        Button("96 (web)")     { job.preset.pdfDPI = 96 }
                        Button("144 (Retina)") { job.preset.pdfDPI = 144 }
                        Button("200")          { job.preset.pdfDPI = 200 }
                        Button("300 (print)")  { job.preset.pdfDPI = 300 }
                        Button("600 (hi-res)") { job.preset.pdfDPI = 600 }
                        Button("1000 (archive)") { job.preset.pdfDPI = 1000 }
                        Button("1200")         { job.preset.pdfDPI = 1200 }
                    }
                    .frame(maxWidth: 100)
                }
                HStack {
                    Text("JPEG quality")
                    Slider(value: $job.preset.pdfJPEGQuality, in: 0.2...1.0)
                    Text("\(Int(job.preset.pdfJPEGQuality * 100))%").monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
    }

    private var audioControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Codec", selection: $job.preset.audioCodec) {
                ForEach(AudioCodec.allCases) { Text($0.rawValue).tag($0) }
            }
            if !job.preset.audioCodec.lossless {
                HStack {
                    Text("Bitrate")
                    Slider(value: Binding(
                        get: { Double(job.preset.audioBitrateKbps) },
                        set: { job.preset.audioBitrateKbps = Int($0) }
                    ), in: 32...320, step: 8)
                    Text("\(job.preset.audioBitrateKbps) kbps").monospacedDigit()
                        .frame(width: 80, alignment: .trailing)
                }
            } else {
                Text("FLAC is lossless — bitrate ignored")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Picker("Channels", selection: $job.preset.audioChannels) {
                    ForEach(AudioChannels.allCases) { Text($0.rawValue).tag($0) }
                }
                .frame(maxWidth: 200)
                Picker("Sample rate", selection: $job.preset.audioSampleRate) {
                    ForEach(AudioSampleRate.allCases) { Text($0.rawValue).tag($0) }
                }
                .frame(maxWidth: 200)
            }
            HStack {
                Toggle("Normalize loudness", isOn: $job.preset.loudnessNormalize)
                if job.preset.loudnessNormalize {
                    Picker("Target", selection: $job.preset.loudnessTargetLUFS) {
                        Text("-23 LUFS (broadcast)").tag(-23.0)
                        Text("-16 LUFS (streaming)").tag(-16.0)
                        Text("-14 LUFS (loud)").tag(-14.0)
                    }
                    .frame(maxWidth: 220)
                }
            }
        }
    }

    // MARK: shared rows

    private var sizingPicker: some View {
        Picker("Sizing", selection: Binding(
            get: { sizingTag(job.preset.sizingMode) },
            set: { tag in
                switch tag {
                case "q":   job.preset.sizingMode = .quality
                case "br":  job.preset.sizingMode = .targetBitrate(2000)
                case "sz":  job.preset.sizingMode = .targetSizeMB(25)
                default:    job.preset.sizingMode = .quality
                }
            }
        )) {
            Text("Quality").tag("q")
            Text("Bitrate").tag("br")
            Text("Target size").tag("sz")
        }
        .pickerStyle(.segmented)
    }

    private func sizingTag(_ m: Preset.SizingMode) -> String {
        switch m {
        case .quality: return "q"
        case .targetBitrate: return "br"
        case .targetSizeMB: return "sz"
        }
    }

    private var qualitySlider: some View {
        HStack {
            Text("Quality")
            Slider(value: $job.preset.quality, in: 0...1)
            Text("\(Int(job.preset.quality * 100))%").monospacedDigit()
                .frame(width: 44, alignment: .trailing)
        }
    }

    private var resizeRow: some View {
        HStack {
            Toggle(isOn: Binding(
                get: { job.preset.maxWidth != nil },
                set: { on in job.preset.maxWidth = on ? (job.preset.maxWidth ?? 1280) : nil }
            )) { Text("Resize") }
            if job.preset.maxWidth != nil {
                Stepper(value: Binding(
                    get: { job.preset.maxWidth ?? 1280 },
                    set: { job.preset.maxWidth = $0 }
                ), in: 240...7680, step: 80) {
                    Text("Max width: \(job.preset.maxWidth ?? 1280) px")
                }
            }
        }
    }

    private var commonControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Strip metadata", isOn: $job.preset.stripMetadata)
            Toggle("Keep original if compression makes file bigger", isOn: $job.preset.skipIfLarger)
            Toggle("Move source to Trash after success", isOn: $job.preset.deleteSourceOnSuccess)
                .foregroundStyle(job.preset.deleteSourceOnSuccess ? .orange : .primary)
        }
    }

    // MARK: actions

    private var actions: some View {
        HStack {
            Button {
                queue.run(job)
            } label: {
                Label("Compress", systemImage: "play.fill")
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(running)

            Button(role: .destructive) {
                queue.remove(job)
            } label: {
                Label("Remove", systemImage: "trash")
            }
            .disabled(running)

            Spacer()

            if case .running(let p) = job.status {
                ProgressView(value: p).frame(width: 160)
            }
        }
    }

    private func resultBlock(url: URL, original: Int64, new: Int64, keptOriginal: Bool) -> some View {
        let saved = original > 0 ? Int((1 - Double(new)/Double(original)) * 100) : 0
        let color: Color = keptOriginal ? .orange : .green
        return VStack(alignment: .leading, spacing: 8) {
            Text(keptOriginal ? "Result — kept original" : "Result").font(.headline)
            HStack {
                Label("\(formatBytes(original)) → \(formatBytes(new))",
                      systemImage: keptOriginal ? "exclamationmark.triangle" : "arrow.down.circle.fill")
                    .foregroundStyle(color)
                if !keptOriginal {
                    Text("Saved \(saved)%").bold().foregroundStyle(color)
                } else {
                    Text("compression would have made it bigger").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            Text(url.path).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 12).fill(color.opacity(0.08)))
    }

    private var running: Bool {
        if case .running = job.status { return true }
        return false
    }

    // MARK: helpers

    private func scheduleEstimate() {
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000) // debounce 250ms
            if Task.isCancelled { return }
            await queue.refreshEstimate(job)
        }
    }

    private func loadThumb() async {
        let size = CGSize(width: 280, height: 200)
        let req = QLThumbnailGenerator.Request(
            fileAt: job.inputURL, size: size, scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: .all
        )
        do {
            let rep = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: req)
            await MainActor.run { thumb = rep.nsImage }
        } catch {}
    }
}
