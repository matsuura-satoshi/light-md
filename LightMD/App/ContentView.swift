import SwiftUI
import WebKit
import UniformTypeIdentifiers

struct ContentView: View {
    /// The file this window is bound to (the `WindowGroup(for: URL.self)`
    /// value). Set at creation by `openWindow(value:)`; written back whenever
    /// this window shows another file (first file of an event, drop, Open…),
    /// so the window stays findable by URL.
    @Binding var fileURL: URL?

    @Environment(\.openWindow) private var openWindow
    @State private var appState = AppState()
    @State private var tocHeadings: [TOCHeading] = []
    @State private var activeHeadingID: String?
    @State private var isDropTargeted = false
    @State private var printShortcutMonitor: Any?
    @State private var hostingWindow = HostingWindowRef()

    var body: some View {
        ZStack(alignment: .trailing) {
            // Bridge to the hosting NSWindow: applies the persisted frame on
            // appear and writes the current frame back on resize/move. Zero
            // visual footprint.
            WindowStateBinder()
                .frame(width: 0, height: 0)
            HostingWindowReader(ref: hostingWindow)
                .frame(width: 0, height: 0)

            // Theme background — always rendered underneath so that the
            // transparent WKWebView never exposes the NSWindow default
            // background during its async HTML load.
            appState.themeManager.backgroundColor
                .ignoresSafeArea()

            // Main content — overlays the theme background once rendered.
            if !appState.renderedHTML.isEmpty {
                MarkdownWebView(
                    htmlContent: appState.renderedHTML,
                    bodyHTML: appState.bodyHTML,
                    themeCSS: appState.themeCSS,
                    fontOverrideCSS: appState.fontOverrideCSS,
                    scrollTarget: appState.scrollTarget,
                    exportTrigger: appState.exportTrigger,
                    onTOCExtracted: { headings in
                        tocHeadings = headings
                    },
                    onActiveHeadingChanged: { id in
                        activeHeadingID = id
                    },
                    onScrollComplete: {
                        appState.scrollTarget = nil
                    }
                )
            }

            // TOC sidebar — overlaid on the right
            if appState.isTOCVisible {
                TOCSidebar(
                    headings: tocHeadings,
                    activeID: activeHeadingID,
                    accent: appState.themeManager.accentColor
                ) { id in
                    appState.scrollToHeading(id)
                }
                .transition(.move(edge: .trailing))
            }

            // Drop highlight overlay
            if isDropTargeted {
                let accent = appState.themeManager.accentColor
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(accent, lineWidth: 3)
                    .background(accent.opacity(0.08))
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: appState.isTOCVisible)
        .frame(minWidth: 600, minHeight: 400)
        .navigationTitle(appState.currentFileURL?.lastPathComponent ?? "LightMD")
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let u = item as? URL {
                    url = u
                } else {
                    url = nil
                }
                guard let url,
                      ["md", "markdown"].contains(url.pathExtension.lowercased())
                else { return }
                Task { @MainActor in
                    appState.openFile(url)
                }
            }
            return true
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    appState.requestExport()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .help("Export as PDF")
                .disabled(appState.renderedHTML.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    appState.isTOCVisible.toggle()
                } label: {
                    Image(systemName: "list.bullet.rectangle")
                }
                .help("Toggle Table of Contents")
            }
        }
        .focusedSceneValue(\.appState, appState)
        .onAppear {
            DocumentWindowOpener.shared.register(openWindow)
            if let fileURL, appState.currentFileURL == nil {
                appState.openFile(fileURL)
            }
            installPrintShortcutMonitor()
        }
        .onDisappear {
            removePrintShortcutMonitor()
        }
        // Route open-document events here instead of letting SwiftUI create
        // a new window: events for this window's own file (preferred over
        // any other window), and, while this window is still empty, any
        // file, so an empty window is reused rather than left behind.
        .handlesExternalEvents(
            preferring: fileURL.map { [$0.absoluteString] } ?? [],
            allowing: fileURL.map { [$0.absoluteString] } ?? ["*"]
        )
        .onOpenURL { url in
            // This is the window SwiftUI picked for the event: a fresh or
            // empty window (it gets the event's first file), or the window
            // already showing this file.
            guard DocumentWindowOpener.isMarkdown(url) else { return }
            if appState.currentFileURL == nil {
                // Bind right away, so a duplicate delivery of the same URL
                // through AppDelegate finds this window by value.
                fileURL = url
                appState.openFile(url)
            } else if appState.currentFileURL == url {
                openWindow(value: url)  // already shown here: bring to front
            } else {
                // The preference match is string-based and looser than
                // equality; never replace this window's file.
                openWindow(value: url)
            }
        }
        .onChange(of: appState.currentFileURL) { _, newURL in
            // Drop / Open… changed the shown file: keep the value in sync.
            if fileURL != newURL {
                fileURL = newURL
            }
        }
        .onChange(of: fileURL) { _, newURL in
            // The value changed from outside (e.g. state restoration after
            // the view appeared): show that file.
            if let newURL, newURL != appState.currentFileURL {
                appState.openFile(newURL)
            }
        }
        .onChange(of: appState.themeManager.preferences.selectedTheme) { _, _ in
            appState.bindActiveThemeWatcher()
            if !appState.markdownContent.isEmpty {
                appState.refreshCSSOnly()
            }
        }
        .onChange(of: appState.themeManager.preferences.fontFamily) { _, _ in
            if !appState.markdownContent.isEmpty {
                appState.refreshCSSOnly()
            }
        }
        .onChange(of: appState.themeManager.preferences.fontSize) { _, _ in
            if !appState.markdownContent.isEmpty {
                appState.refreshCSSOnly()
            }
        }
        .onChange(of: appState.themeManager.preferences.contentWidth) { _, _ in
            if !appState.markdownContent.isEmpty {
                appState.refreshCSSOnly()
            }
        }
    }

    // SwiftUI's CommandGroup(replacing: .printItem) with .keyboardShortcut("p")
    // does not reliably install a Cmd+P key equivalent on macOS (same class of
    // issue as the Cmd+T saga — see commits 2e5cece / 9989347 / 7108e3e). A
    // local NSEvent monitor runs before WebKit and before the SwiftUI command
    // chain, so it is the robust escape hatch.
    //
    // A local monitor sees every key event in the app, and each document
    // window installs its own; in practice the most recently installed one
    // runs first.
    // So each monitor only acts on Cmd+P aimed at its own window — otherwise
    // the newest window would export its document whichever window the user
    // pressed Cmd+P in.
    private func installPrintShortcutMonitor() {
        guard printShortcutMonitor == nil else { return }
        let stateBox = appState
        let windowRef = hostingWindow
        printShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "p",
                  let target = event.window, target === windowRef.window,
                  !stateBox.renderedHTML.isEmpty
            else { return event }
            stateBox.requestExport()
            return nil
        }
    }

    private func removePrintShortcutMonitor() {
        if let monitor = printShortcutMonitor {
            NSEvent.removeMonitor(monitor)
            printShortcutMonitor = nil
        }
    }
}

/// Weak handle to the `NSWindow` hosting a view, filled in by
/// `HostingWindowReader`.
@MainActor
private final class HostingWindowRef {
    weak var window: NSWindow?
}

/// Zero-size view that records the window it is placed in.
private struct HostingWindowReader: NSViewRepresentable {
    let ref: HostingWindowRef

    func makeNSView(context: Context) -> NSView { ReaderView(ref: ref) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ReaderView: NSView {
        let ref: HostingWindowRef

        init(ref: HostingWindowRef) {
            self.ref = ref
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Keep the last window on detach; the weak ref clears itself
            // when the window goes away.
            guard let window else { return }
            ref.window = window
        }
    }
}
