import SwiftUI

struct BarkApp: App {
    @State private var state = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(state: state)
        } label: {
            if state.activity == .idle, state.isReady, let dog = Self.menuBarDog {
                Image(nsImage: dog)
            } else {
                Image(systemName: menuIcon)
            }
        }

        Window("Set Up Bark", id: "setup") {
            SetupView(state: state)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(state.setupComplete ? .suppressed : .presented)

        Settings {
            SettingsView(state: state)
        }
    }

    /// The dog from artwork/bark-menubar.svg, as a template image so macOS tints it for the menu bar.
    private static let menuBarDog: NSImage? = {
        guard let image = NSImage(named: "MenuBarIcon") else { return nil }
        image.isTemplate = true
        return image
    }()

    private var menuIcon: String {
        switch state.activity {
        case .recording: return "mic.fill"
        case .transcribing: return "ellipsis.circle"
        case .idle:
            if state.isReady { return "waveform" }
            if state.model == .downloading || state.model == .preparing { return "hourglass" }
            return "exclamationmark.triangle"
        }
    }
}

private struct MenuContent: View {
    let state: AppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Text(statusText)

        if state.failedRecordingURL != nil {
            Divider()
            Button("Retry Failed Recording") {
                state.retryFailedRecording()
            }
            Button("Reveal Saved Recording in Finder") {
                state.revealFailedRecording()
            }
            Button("Dismiss Saved Recording") {
                state.dismissFailedRecording()
            }
        }

        if !state.recentTranscripts.isEmpty {
            Divider()
            Button("Copy Last: “\(preview(state.lastTranscript))”") {
                copyToClipboard(state.lastTranscript)
            }
            Menu("Recent (\(state.recentTranscripts.count))") {
                ForEach(Array(state.recentTranscripts.enumerated()), id: \.offset) { _, text in
                    Button("“\(preview(text, limit: 50))”") {
                        copyToClipboard(text)
                    }
                }
                Divider()
                Button("Clear Recent") {
                    state.clearRecentTranscripts()
                }
            }
        }

        Divider()
        Button("Settings…") {
            openSettings()
            NSApp.activate(ignoringOtherApps: true)
        }
        .keyboardShortcut(",")

        if !state.isReady {
            Button("Setup…") {
                openWindow(id: "setup")
                NSApp.activate(ignoringOtherApps: true)
            }
        }

        Divider()
        Button("Quit Bark") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var statusText: String {
        if state.microphone != .authorized { return "Microphone access needed" }
        if !state.hotkeyActive { return "Accessibility access needed" }
        switch state.model {
        case .missing: return "Speech model not downloaded"
        case .downloading: return "Downloading speech model…"
        case .preparing: return "Preparing speech model (first launch takes about 1.5 min)…"
        case .failed: return "Speech model failed to load"
        case .ready:
            if state.doubleTapEnabled {
                return "Ready: hold or double-tap \(state.hotkeyPreset.shortName)"
            }
            return "Ready: hold \(state.hotkeyPreset.shortName) to dictate"
        }
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func preview(_ text: String, limit: Int = 40) -> String {
        let singleLine = text.replacingOccurrences(of: "\n", with: " ")
        return singleLine.count > limit ? String(singleLine.prefix(limit)) + "…" : singleLine
    }
}
