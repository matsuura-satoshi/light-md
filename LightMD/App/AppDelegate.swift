import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
    }

    /// Receives the 2nd and later files of a multi-file open event. SwiftUI
    /// hands only the first one to the window it creates for the event (see
    /// `DocumentWindowOpener`).
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            DocumentWindowOpener.shared.open(urls)
        }
    }
}
