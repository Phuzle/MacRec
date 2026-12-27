import Foundation
import AppKit
import ScreenCaptureKit
import SwiftUI
import Carbon.HIToolbox
import Combine

@MainActor
final class RecorderController: ObservableObject {
    enum State: Equatable { case idle, countdown(Int), recording, paused, finishing }

    static let shared = RecorderController()

    @Published var state: State = .idle
    @Published var elapsed: TimeInterval = 0
    @Published var selectedDisplayID: CGDirectDisplayID?
    @Published var selectedWindowID: CGWindowID?
    @Published var region: (displayID: CGDirectDisplayID, rect: CGRect)?
    @Published var lastError: String?

    let catalog = SourceCatalog()
    private let store = SettingsStore.shared
    private let cursor = CursorTracker()
    var recordsMic: Bool { store.s.recordMic }
    @Published var micLevel: Float = 0          // 0...1, smoothed peak
    @Published var micWarning: String?          // "Mic is clipping" / "No mic signal"
    private var lastLoud = Date()
    private var lastClip = Date.distantPast
    private func handleMic(_ pk: Float) {
        let now = Date()
        if pk > 0.02 { lastLoud = now }
        if pk > 0.98 { lastClip = now }
        micLevel = max(pk, micLevel * 0.85)
        if now.timeIntervalSince(lastClip) < 3 { micWarning = "Mic is clipping, lower the input volume" }
        else if now.timeIntervalSince(lastLoud) > 10 { micWarning = "No mic signal" }
        else { micWarning = nil }
    }
    private let hud = HUDPanel()
    private let bubble = CameraBubble()
    private let hotkeys = HotKeys()
    private var timer: Timer?
    private var runningSince: Date?
    private var accumulated: TimeInterval = 0
    private var countdownTask: Task<Void, Never>?
    private var current: (id: UUID, folder: String, rect: CGRect)?
    private var engineRef = RecordingEngine()

    var isActive: Bool { state != .idle }

    // MARK: Devices, also mid-recording (the HUD's mic and camera menus)

    /// The mic is silenced for now (mid-recording "Off"): the track keeps going, as silence.
    @Published private(set) var micMuted = false
    /// True once this recording's engine is capturing. Before that (the countdown), the mic menus change the
    /// settings the recording will start with; after it, they change the running capture.
    @Published private(set) var engineLive = false
    /// A recording that started without the mic has no mic track, so the mic can't be turned on until the next one.
    var micTrackMissing: Bool { engineLive && !engineRef.hasMicTrack }
    /// Whether the mic is off: for the next recording (Settings) or, while capturing, for this one.
    var micIsOff: Bool { engineLive ? (!engineRef.hasMicTrack || micMuted) : !store.s.recordMic }
    var cameraShown: Bool { bubble.isShown }

    /// Picks a microphone (nil: the system default). While capturing it switches without stopping.
    func chooseMic(_ id: String?) {
        store.s.micDeviceId = id
        guard engineLive else { store.s.recordMic = true; return }
        guard engineRef.hasMicTrack else { return }
        micMuted = false
        engineRef.setMicMuted(false)
        Task { do { try await engineRef.switchMicrophone(to: id) } catch { lastError = "Couldn't switch the microphone: \(error.localizedDescription)" } }
    }

    /// Mic off: the next recordings go without it (also the one counting down); a running one carries on in silence.
    func micOff() {
        guard engineLive else { store.s.recordMic = false; return }
        micMuted = true
        engineRef.setMicMuted(true)
    }

    /// Picks a camera for the bubble and shows it (also mid-recording, where the bubble is part of the picture).
    func chooseCamera(_ id: String?) {
        store.s.cameraDeviceId = id
        store.s.cameraBubble = true
        if isActive { Task { await bubble.show(deviceID: id); objectWillChange.send() } }
    }

    func cameraOff() {
        store.s.cameraBubble = false
        if isActive { bubble.hide(); objectWillChange.send() }
    }
    /// The one timer format, shared by the menu bar, the menu and the HUD.
    var elapsedText: String { Self.format(elapsed) }
    static func format(_ seconds: TimeInterval) -> String {
        let t = Int(seconds.isFinite ? max(0, seconds) : 0)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
    }

    private var shortcutWatch: AnyCancellable?

    /// Registers the record and pause shortcuts from Settings, and registers them again whenever they change
    /// (from the API, or anywhere else that edits `SettingsStore.s`).
    func installHotKeys() {
        registerHotKeys(store.s)
        guard shortcutWatch == nil else { return }
        shortcutWatch = store.$s.map { [$0.recordShortcut.string, $0.pauseShortcut.string] }.removeDuplicates().dropFirst()
            .sink { [weak self] _ in
                // $s publishes before the new value is stored; read it on the next turn.
                DispatchQueue.main.async { MainActor.assumeIsolated { guard let self else { return }; self.registerHotKeys(self.store.s) } }
            }
    }

    private func registerHotKeys(_ s: AppSettings) {
        hotkeys.unregisterAll()
        let rec = s.recordShortcut, pause = s.pauseShortcut
        hotkeys.register(keyCode: rec.keyCode, modifiers: rec.carbonModifiers, id: 1) { [weak self] in
            Task { @MainActor in await self?.toggle() }
        }
        hotkeys.register(keyCode: pause.keyCode, modifiers: pause.carbonModifiers, id: 2) { [weak self] in
            Task { @MainActor in self?.togglePause() }
        }
    }

    func toggle() async {
        switch state {
        case .idle: await start()
        case .recording, .paused: await stop()
        case .countdown: cancelCountdown()      // same shortcut backs out of the countdown
        case .finishing: break
        }
    }

    // MARK: Start

    /// Starts a recording. `mode` overrides the default capture mode from Settings (the menu's Record Display/Window/Region).
    func start(mode: CaptureMode? = nil) async {
        guard state == .idle else { return }
        lastError = nil
        let s = store.s
        if let free = try? Paths.recordings.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free < 2_000_000_000 {
            lastError = "Less than 2 GB free disk space — free some up before recording."; return
        }
        await catalog.refresh()
        if catalog.permissionDenied { lastError = "Screen Recording permission is needed. Enable MacRec in System Settings → Privacy & Security → Screen & System Audio Recording, then relaunch."; return }

        // Resolve source
        let source: CaptureRequest.Source
        var regionRect: CGRect?
        var displayFrame: CGRect?
        switch mode ?? s.captureMode {
        case .display:
            guard let d = catalog.displays.first(where: { $0.displayID == selectedDisplayID }) ?? catalog.displays.first else { lastError = "No display found"; return }
            source = .display(d); displayFrame = d.frame
        case .window:
            guard let w = catalog.windows.first(where: { $0.windowID == selectedWindowID }) else { lastError = "Pick a window first"; return }
            source = .window(w); displayFrame = w.frame
        case .region:
            var pick = region
            if pick == nil {
                guard let r = await RegionSelector.select(),
                      let id = r.screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return }
                pick = (id, r.rect); region = pick
            }
            guard let p = pick, let d = catalog.displays.first(where: { $0.displayID == p.displayID }) else { lastError = "Region display not found"; region = nil; return }
            source = .display(d); regionRect = p.rect
            displayFrame = CGRect(x: d.frame.minX + p.rect.minX, y: d.frame.minY + p.rect.minY, width: p.rect.width, height: p.rect.height)
        }

        micMuted = false
        if s.cameraBubble { await bubble.show(deviceID: s.cameraDeviceId) }

        // Countdown
        if s.countdown > 0 {
            hud.show(self)
            let task = Task { @MainActor in
                for n in stride(from: s.countdown, to: 0, by: -1) {
                    state = .countdown(n)
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled { return }
                }
            }
            countdownTask = task
            state = .countdown(s.countdown)
            await task.value
            countdownTask = nil
            guard case .countdown = state else { return }   // cancelled
        }

        // The mic menus work during the countdown: start with what they say now.
        var settings = s
        settings.recordMic = store.s.recordMic
        settings.micDeviceId = store.s.micDeviceId

        // Output location
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmmss"
        let folder = f.string(from: Date())
        let dir = Paths.recordings.appendingPathComponent(folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rawURL = dir.appendingPathComponent("raw.mov")

        let eng = RecordingEngine()
        eng.onStopped = { [weak self] err in
            Task { @MainActor in
                guard let self, self.state == .recording || self.state == .paused else { return }
                self.lastError = err?.localizedDescription
                await self.stop()
            }
        }
        engineRef = eng
        micLevel = 0; micWarning = nil; lastLoud = Date(); lastClip = .distantPast
        if settings.recordMic { eng.onMicLevel = { [weak self] pk in Task { @MainActor in self?.handleMic(pk) } } }
        do {
            try await eng.start(CaptureRequest(source: source, region: regionRect, settings: settings), to: rawURL)
        } catch {
            lastError = "Could not start: \(error.localizedDescription)"
            teardown(); return
        }
        engineLive = true
        // The mic menus stayed live while the engine started (engineLive false), so they changed the settings, not
        // the capture: catch the capture up, or "Off" in that gap would record the mic anyway.
        if eng.hasMicTrack {
            if !store.s.recordMic {
                micMuted = true
                eng.setMicMuted(true)
            } else if store.s.micDeviceId != settings.micDeviceId {
                let id = store.s.micDeviceId
                Task { do { try await eng.switchMicrophone(to: id) } catch { lastError = "Couldn't switch the microphone: \(error.localizedDescription)" } }
            }
        }
        current = (UUID(), folder, displayFrame ?? .zero)
        if case .window(let w) = source { cursor.start(windowID: w.windowID) } else { cursor.start() }
        accumulated = 0; runningSince = Date(); elapsed = 0
        state = .recording
        hud.show(self)
        // Common modes: the timers and the disk check keep going while a menu is open.
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.elapsed = self.accumulated + (self.runningSince.map { Date().timeIntervalSince($0) } ?? 0)
                // Stop cleanly before the disk fills up and corrupts the file.
                if Int(self.elapsed) % 5 == 0, self.state == .recording,
                   let free = try? Paths.recordings.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
                   free < 500_000_000 {
                    self.lastError = "Stopped: less than 500 MB of disk space left."
                    Task { await self.stop() }
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Starts a recording without waiting for the countdown or the capture to begin (the web UI's Record button).
    /// `region` always opens the region picker, even when a region was picked before.
    func startDetached(mode: CaptureMode?, displayID: CGDirectDisplayID?, windowID: CGWindowID?) {
        guard state == .idle else { return }
        if let displayID { selectedDisplayID = displayID }
        if let windowID { selectedWindowID = windowID }
        if (mode ?? store.s.captureMode) == .region { region = nil }
        Task { await start(mode: mode) }
    }

    /// The phase names used by the API.
    var phase: (name: String, countdown: Int?) {
        switch state {
        case .idle: return ("idle", nil)
        case .countdown(let n): return ("countdown", n)
        case .recording: return ("recording", nil)
        case .paused: return ("paused", nil)
        case .finishing: return ("finishing", nil)
        }
    }

    func pause() { if state == .recording { togglePause() } }
    func resume() { if state == .paused { togglePause() } }

    func cancelCountdown() {
        countdownTask?.cancel(); countdownTask = nil
        teardown()
    }

    // MARK: Pause / Stop

    func togglePause() {
        switch state {
        case .recording:
            engineRef.pause(); accumulated = elapsed; runningSince = nil; state = .paused
        case .paused:
            engineRef.resume(); runningSince = Date(); state = .recording
        default: break
        }
    }

    func stop() async {
        guard state == .recording || state == .paused, let cur = current else { return }
        state = .finishing
        timer?.invalidate(); timer = nil
        do {
            let r = try await engineRef.stop()
            cursor.stop(writeTo: Paths.recordings.appendingPathComponent(cur.folder).appendingPathComponent("cursor.json"),
                        captureRect: cur.rect, firstFrameHost: r.firstFrameHost, pauses: r.pauses)
            let title = "Recording " + DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short)
            var rec = Recording(id: cur.id, title: title, folder: cur.folder, rawFile: "raw.mov", duration: r.duration,
                                status: .recorded, hasMic: r.hasMic, hasSystem: r.hasSystem)
            rec.base = Paths.recordings.path
            Library.shared.add(rec)
            teardown()
            Pipeline.shared.afterRecording(rec.id)
            NotificationCenter.default.post(name: .macrecShowLibrary, object: nil)
        } catch {
            cursor.stop(writeTo: URL(fileURLWithPath: "/dev/null"), captureRect: .zero, firstFrameHost: 0, pauses: [])
            lastError = error.localizedDescription
            teardown()
        }
    }

    private func teardown() {
        timer?.invalidate(); timer = nil
        hud.hide(); bubble.hide()
        engineLive = false; micMuted = false
        current = nil; state = .idle; elapsed = 0
    }
}

extension Notification.Name { static let macrecShowLibrary = Notification.Name("macrec.showLibrary") }
