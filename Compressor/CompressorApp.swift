import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let queue = JobQueue()
    // Finder "Open With", drag onto Dock icon, `open -a Compressor file`
    func application(_ application: NSApplication, open urls: [URL]) {
        queue.add(urls: urls)
    }
}

@main
struct CompressorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Compressor", id: "main") { // single window: opening files must not spawn new windows
            ContentView(queue: delegate.queue)
                .frame(minWidth: 720, minHeight: 480)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}
