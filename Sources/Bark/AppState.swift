import AVFoundation
import AppKit
import ApplicationServices
import Observation
import ServiceManagement

@MainActor
@Observable
final class AppState {
    enum ModelPhase: Equatable {
        case missing
        case downloading
        case preparing
        case ready
        case failed(String)
    }

    enum Activity: Equatable {
        case idle
        case recording
        case transcribing
    }

    private static let minHoldDuration: TimeInterval = 0.3
    private static let doubleTapWindow: TimeInterval = 0.35
    private static let trailingCaptureNanoseconds: UInt64 = 150_000_000
    private static let silencePeakThreshold: Float = 0.002
    private static let maxRecentTranscripts = 5

    var microphone: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    var accessibility = AXIsProcessTrusted()
    var hotkeyActive = false
    var needsInputMonitoring = false

    var model: ModelPhase = ModelStore.isDownloaded ? .preparing : .missing
    var downloadedBytes: Int64 = 0

    var activity: Activity = .idle
    var isHandsFree = false
    var level: Float = 0
    var recentTranscripts: [String] = []
    var lastError: String?
    var failedRecordingURL: URL?

    var availableInputDevices: [AudioInputDevice] = AudioInputDevice.availableDevices()
    var replacements: [ReplacementRule] = ReplacementStore.load()

    var setupComplete: Bool {
        didSet { UserDefaults.standard.set(setupComplete, forKey: "setupComplete") }
    }

    var hotkeyPreset: HotkeyPreset {
        didSet {
            UserDefaults.standard.set(hotkeyPreset.rawValue, forKey: "hotkeyPreset")
            hotkey.preset = hotkeyPreset
        }
    }

    var doubleTapEnabled: Bool {
        didSet { UserDefaults.standard.set(doubleTapEnabled, forKey: "doubleTapEnabled") }
    }

    /// Empty string means System Default.
    var inputDeviceUID: String {
        didSet { UserDefaults.standard.set(inputDeviceUID, forKey: "inputDeviceUID") }
    }

    var openAtLogin = SMAppService.mainApp.status == .enabled {
        didSet {
            guard openAtLogin != oldValue else { return }
            do {
                if openAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                lastError = error.localizedDescription
            }
            openAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    var lastTranscript: String { recentTranscripts.first ?? "" }

    var isReady: Bool {
        microphone == .authorized && hotkeyActive && model == .ready
    }

    private let recorder = Recorder()
    private let hotkey = Hotkey()
    private let hud = HUD()
    private var transcriber: Transcriber?
    private var recordingStart = Date()
    private var lastTapRelease: Date?
    private var ignoreNextRelease = false
    private var cancelled = false
    private var pollTimer: Timer?
    /// The app that received the last paste, while nothing was typed or clicked since.
    /// The next transcript into that app continues the same text and needs a separating space.
    private var continuationTarget: pid_t?

    init() {
        setupComplete = UserDefaults.standard.bool(forKey: "setupComplete")
        hotkeyPreset =
            UserDefaults.standard.string(forKey: "hotkeyPreset").flatMap(HotkeyPreset.init(rawValue:))
            ?? .rightOption
        doubleTapEnabled = UserDefaults.standard.object(forKey: "doubleTapEnabled") as? Bool ?? true
        inputDeviceUID = UserDefaults.standard.string(forKey: "inputDeviceUID") ?? ""
        hotkey.preset = hotkeyPreset

        recorder.onLevel = { [weak self] rms in
            DispatchQueue.main.async { self?.level = rms }
        }
        hotkey.onPress = { [weak self] in MainActor.assumeIsolated { self?.handleHotkeyPress() } }
        hotkey.onRelease = { [weak self] in MainActor.assumeIsolated { self?.handleHotkeyRelease() } }
        hotkey.onChord = { [weak self] in MainActor.assumeIsolated { self?.handleChord() } }
        hotkey.onEscape = { [weak self] in MainActor.assumeIsolated { self?.handleEscape() } }
        hotkey.onInput = { [weak self] in MainActor.assumeIsolated { self?.continuationTarget = nil } }

        refreshPermissions()
        ensurePermissionPollingIfNeeded()
        if model == .preparing { Task { await loadModel() } }
    }

    // MARK: Permissions

    func refreshPermissions() {
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        accessibility = AXIsProcessTrusted()
        if accessibility, !hotkeyActive {
            hotkeyActive = hotkey.start()
            // Accessibility normally covers a listen-only tap; if it does not, Input Monitoring is the fallback.
            needsInputMonitoring = !hotkeyActive
        }
        if microphone == .authorized, hotkeyActive {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }

    private func ensurePermissionPollingIfNeeded() {
        guard pollTimer == nil, !(microphone == .authorized && hotkeyActive) else { return }
        // Permission changes happen in System Settings, so poll until granted.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPermissions() }
        }
    }

    func requestMicrophone() {
        ensurePermissionPollingIfNeeded()
        if microphone == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async { self.refreshPermissions() }
            }
        } else {
            openSettings("Privacy_Microphone")
        }
    }

    func requestAccessibility() {
        ensurePermissionPollingIfNeeded()
        // Adds Bark to the Accessibility list (switched off) so the user only has to flip the switch.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openSettings("Privacy_Accessibility")
    }

    func requestInputMonitoring() {
        ensurePermissionPollingIfNeeded()
        _ = CGRequestListenEventAccess()
        openSettings("Privacy_ListenEvent")
    }

    private func openSettings(_ anchor: String) {
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
    }

    // MARK: Devices & Replacements

    func refreshInputDevices() {
        availableInputDevices = AudioInputDevice.availableDevices()
    }

    func reloadReplacements() {
        replacements = ReplacementStore.load()
    }

    func saveReplacements() {
        ReplacementStore.save(replacements)
    }

    func clearRecentTranscripts() {
        recentTranscripts.removeAll()
    }

    // MARK: Model

    func downloadModel() {
        guard model == .missing || isFailed else { return }
        model = .downloading
        Task {
            do {
                try await ModelStore.download { bytes in
                    DispatchQueue.main.async { self.downloadedBytes = bytes }
                }
                await loadModel()
            } catch {
                model = .failed(error.localizedDescription)
            }
        }
    }

    private var isFailed: Bool {
        if case .failed = model { return true }
        return false
    }

    private func loadModel() async {
        model = .preparing
        do {
            transcriber = try await Transcriber.load()
            model = .ready
        } catch {
            model = .failed(error.localizedDescription)
        }
    }

    // MARK: Dictation

    private func handleHotkeyPress() {
        if activity == .recording, isHandsFree {
            ignoreNextRelease = true
            finishRecording()
            return
        }
        guard activity == .idle else { return }
        let startHandsFree =
            doubleTapEnabled
            && lastTapRelease.map { Date().timeIntervalSince($0) <= Self.doubleTapWindow } == true
        lastTapRelease = nil
        beginRecording(handsFree: startHandsFree)
    }

    private func handleHotkeyRelease() {
        if ignoreNextRelease {
            ignoreNextRelease = false
            return
        }
        guard activity == .recording, !cancelled, !isHandsFree else { return }
        // A short tap is not push-to-talk; remember it in case the user double-taps for hands-free mode.
        if Date().timeIntervalSince(recordingStart) <= Self.minHoldDuration {
            _ = recorder.stop()
            level = 0
            activity = .idle
            hud.hide()
            if doubleTapEnabled { lastTapRelease = Date() }
            return
        }
        lastTapRelease = nil
        finishRecording()
    }

    private func handleChord() {
        lastTapRelease = nil
        if activity == .recording, !isHandsFree {
            cancelRecording()
        }
    }

    private func handleEscape() {
        if activity == .recording, isHandsFree {
            cancelRecording()
        }
    }

    private func beginRecording(handsFree: Bool) {
        guard microphone == .authorized, model == .ready else {
            hud.flash(model == .ready ? "Microphone access is off" : "Speech model is not ready yet")
            return
        }
        do {
            try recorder.start(deviceUID: inputDeviceUID.isEmpty ? nil : inputDeviceUID)
        } catch {
            hud.flash(error.localizedDescription)
            return
        }
        cancelled = false
        isHandsFree = handsFree
        ignoreNextRelease = handsFree
        recordingStart = Date()
        activity = .recording
        hud.show(self)
    }

    private func cancelRecording() {
        guard activity == .recording else { return }
        cancelled = true
        isHandsFree = false
        ignoreNextRelease = false
        _ = recorder.stop()
        activity = .idle
        level = 0
        hud.hide()
    }

    private func finishRecording() {
        guard activity == .recording else { return }
        isHandsFree = false
        activity = .transcribing
        level = 0
        hud.show(self)
        Task {
            // Brief trailing capture so releasing the key right as you finish speaking does not clip the last syllable.
            try? await Task.sleep(nanoseconds: Self.trailingCaptureNanoseconds)
            let recording = recorder.stop()
            guard recording.peakRMS >= Self.silencePeakThreshold, !recording.samples.isEmpty, let transcriber else {
                activity = .idle
                hud.hide()
                return
            }
            await transcribeAndDeliver(samples: recording.samples, transcriber: transcriber)
        }
    }

    private func transcribeAndDeliver(samples: [Float], transcriber: Transcriber) async {
        do {
            let text: String
            do {
                text = try await transcriber.transcribe(samples)
            } catch {
                // Retry once automatically with a fresh decoder state before giving up.
                text = try await transcriber.transcribe(samples)
            }
            activity = .idle
            hud.hide()
            guard !text.isEmpty else { return }
            deliver(text)
        } catch {
            activity = .idle
            lastError = error.localizedDescription
            if let savedURL = saveFailedRecording(samples) {
                failedRecordingURL = savedURL
                hud.flash("Transcription failed — recording saved", duration: 3.0)
            } else {
                hud.flash("Transcription failed: \(error.localizedDescription)", duration: 3.0)
            }
        }
    }

    private func deliver(_ text: String) {
        recentTranscripts.insert(text, at: 0)
        if recentTranscripts.count > Self.maxRecentTranscripts {
            recentTranscripts.removeLast(recentTranscripts.count - Self.maxRecentTranscripts)
        }
        let target = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let continues = target != nil && target == continuationTarget
        Inserter.paste(continues ? " " + text : text)
        continuationTarget = target
    }

    // MARK: Failed Recording Recovery

    private func saveFailedRecording(_ samples: [Float]) -> URL? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let filename = "bark-\(formatter.string(from: Date())).wav"
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bark", isDirectory: true)
            .appendingPathComponent("Failed Recordings", isDirectory: true)
            .appendingPathComponent(filename)
        do {
            try Recorder.saveWAV(samples: samples, to: url)
            return url
        } catch {
            return nil
        }
    }

    func retryFailedRecording() {
        guard activity == .idle, let url = failedRecordingURL, let transcriber else { return }
        activity = .transcribing
        hud.show(self)
        Task {
            do {
                let text = try await transcriber.transcribe(file: url)
                try? FileManager.default.removeItem(at: url)
                failedRecordingURL = nil
                lastError = nil
                activity = .idle
                hud.hide()
                guard !text.isEmpty else {
                    hud.flash("Saved recording contained no speech")
                    return
                }
                deliver(text)
            } catch {
                activity = .idle
                lastError = error.localizedDescription
                hud.flash("Retry failed: \(error.localizedDescription)", duration: 3.0)
            }
        }
    }

    func revealFailedRecording() {
        guard let url = failedRecordingURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func dismissFailedRecording() {
        failedRecordingURL = nil
        lastError = nil
    }
}
