import SwiftUI

/// Opens files handed to the app by the system (Finder double-click,
/// `open a.md b.md`, a drop on the Dock icon) in a window of their own.
///
/// For each open-document event SwiftUI picks one window (a new one, an
/// empty one, or the one already showing the file) and delivers only the
/// event's first file to its `onOpenURL`; the remaining files go to
/// `AppDelegate.application(_:open:)`, which passes them here. This split
/// is observed behaviour (macOS 26.4), not documented, so re-check it when
/// file opening misbehaves on another macOS version.
/// They are opened with `openWindow(value:)`, which binds the file to its
/// window when the window is created. Nothing is matched up by arrival
/// order, so a window can never pick up a file meant for another window,
/// and a file that already has a window is brought to the front instead of
/// being opened a second time.
///
/// `openWindow` can only be read from a view's environment, so every
/// document window registers it on appear. The window SwiftUI creates for
/// an event appears before AppDelegate is called, and a registered action
/// keeps working after its window closes (both observed on macOS 26.4), so
/// one is available by then; anything that arrives earlier waits in
/// `pending`.
@MainActor
final class DocumentWindowOpener {
    static let shared = DocumentWindowOpener()

    private var openWindow: OpenWindowAction?
    private var pending: [URL] = []

    func register(_ action: OpenWindowAction) {
        openWindow = action
        flush()
    }

    func open(_ urls: [URL]) {
        pending += urls.filter(Self.isMarkdown)
        flush()
    }

    private func flush() {
        guard let openWindow, !pending.isEmpty else { return }
        let urls = pending
        pending.removeAll()
        // One turn later, so the window that just took the event's first
        // file has published its value; if the same URL also arrives here,
        // it is then found by value instead of opened twice.
        Task { @MainActor in
            for url in urls {
                openWindow(value: url)
            }
        }
    }

    static func isMarkdown(_ url: URL) -> Bool {
        ["md", "markdown"].contains(url.pathExtension.lowercased())
    }
}
