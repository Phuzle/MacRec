import Foundation
import Combine

/// Turns changes in the app (recorder, library, settings, permissions, mic) into `/api/events` messages.
@MainActor
final class EventBridge {
    private let hub: EventHub
    private var bag = Set<AnyCancellable>()
    private var lastState: RecorderStateDTO?
    private var lastPermissions: PermissionsDTO?
    private var lastSettings: SettingsDTO?
    private var lastItems: [UUID: Recording] = [:]
    private var clients = 0
    private var ticker: Timer?
    private var ticks = 0
    private var preview: MicPreview?
    private var previewDevice: String?
    private var previewSink: AnyCancellable?

    init(hub: EventHub) { self.hub = hub }

    func start() {
        // The counts are read on the main actor, not passed along: changes from two NIO threads can arrive here in
        // either order, and a stale (1) after (0), or (0) after (1), would leave the bridge believing the wrong one.
        hub.onClientsChanged = { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.clientsChanged(self.hub.clientCount, micPreview: self.hub.micPreviewCount)
            }
        }
        let ctl = RecorderController.shared, lib = Library.shared, store = SettingsStore.shared
        let main = DispatchQueue.main
        lastItems = Dictionary(lib.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        lastState = Backend.state()
        lastSettings = Backend.settings()

        // @Published fires before the new value is stored, so read it on the next turn of the main queue.
        Publishers.MergeMany(ctl.$state.map { _ in () }.eraseToAnyPublisher(),
                             ctl.$lastError.map { _ in () }.eraseToAnyPublisher(),
                             ctl.$micWarning.map { _ in () }.eraseToAnyPublisher(),
                             // The disk level decides whether Record is enabled: freeing space while idle must reach
                             // the web UI. Level changes only; the minutes left tick with the state while recording.
                             DiskWatch.shared.$reading.map { $0?.level }.removeDuplicates().map { _ in () }.eraseToAnyPublisher())
            .receive(on: main)
            .sink { [weak self] in self?.stateChanged() }.store(in: &bag)

        ctl.$micLevel
            .throttle(for: .milliseconds(100), scheduler: main, latest: true)
            .sink { [weak self] level in
                guard let self, self.clients > 0 else { return }
                let p = ctl.phase.name
                if p == "recording" || p == "paused" { self.hub.publish("mic", MicDTO(level: Double(level))) }
            }.store(in: &bag)

        lib.$items.receive(on: main).sink { [weak self] _ in self?.libraryChanged() }.store(in: &bag)

        // Settings → AI agents: who is connected, and what they did.
        Publishers.Merge(AgentHub.shared.$revision.map { _ in () }, ctl.$agentRun.map { _ in () })
            .receive(on: main)
            .sink { [weak self] in
                guard let self, self.clients > 0 else { return }
                self.hub.publish("agents", Backend.agents())
            }.store(in: &bag)

        Publishers.Merge(store.$s.map { _ in () }, store.$secrets.map { _ in () })
            .receive(on: main)
            .sink { [weak self] in self?.settingsChanged() }.store(in: &bag)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .debounce(for: .milliseconds(200), scheduler: main)
            .sink { [weak self] _ in self?.settingsChanged() }.store(in: &bag)
    }

    struct MicDTO: Encodable, Sendable { let level: Double }

    // MARK: Changes

    private func stateChanged() {
        let s = Backend.state()
        defer { lastState = s }
        guard clients > 0 else { return }
        if let l = lastState, l.sameExceptTicking(s) { return }
        hub.publish("state", s)
    }

    private func libraryChanged() {
        let items = Library.shared.items
        let now = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        defer { lastItems = now }
        guard clients > 0 else { return }
        for r in items {
            if let old = lastItems[r.id] {
                if old == r { continue }
                var o = old; o.progress = r.progress
                if o == r { hub.publishProgress(id: r.id.apiID, progress: min(max(r.progress, 0), 1)); continue }
            }
            hub.publish("recording", RecordingDTO(r))
        }
        for id in lastItems.keys where now[id] == nil { hub.publish("removed", RemovedDTO(id: id.apiID)) }
    }
    struct RemovedDTO: Encodable, Sendable { let id: String }

    func settingsChanged() {
        let s = Backend.settings()
        if preview != nil, SettingsStore.shared.s.micDeviceId != previewDevice { restartPreview() }
        defer { lastSettings = s }
        guard clients > 0, s != lastSettings else { return }
        hub.publish("settings", s)
    }

    private func permissionsTick() {
        let p = Backend.permissions()
        defer { lastPermissions = p }
        if let l = lastPermissions, l != p { hub.publish("permissions", p) }
    }

    // MARK: Clients

    private func clientsChanged(_ c: Int, micPreview m: Int) {
        clients = c
        if c > 0, ticker == nil {
            lastPermissions = Backend.permissions()
            lastState = Backend.state()
            lastSettings = Backend.settings()
            ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } else if c == 0 {
            ticker?.invalidate(); ticker = nil
        }
        if m > 0, preview == nil { startPreview() } else if m == 0 { stopPreview() }
    }

    private func tick() {
        ticks += 1
        let p = RecorderController.shared.phase.name
        if p == "recording" || p == "paused" || p == "countdown" {
            let s = Backend.state()
            lastState = s
            hub.publish("state", s)
        }
        if ticks % 2 == 0 { permissionsTick(); settingsChanged() }   // launch at login can change in System Settings
        if ticks % 15 == 0 { hub.send(raw: SSE.ping) }
    }

    // MARK: Mic preview (`?micPreview=1`)

    private func startPreview() {
        let p = MicPreview()
        previewDevice = SettingsStore.shared.s.micDeviceId
        p.start(deviceUID: previewDevice)
        preview = p
        previewSink = p.$level
            .throttle(for: .milliseconds(100), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] level in
                guard let self else { return }
                // While recording, everyone already gets the recording's mic level.
                let ph = RecorderController.shared.phase.name
                guard ph != "recording" && ph != "paused" else { return }
                self.hub.send(raw: SSE.frame("mic", MicDTO(level: Double(level))), micPreviewOnly: true)
            }
    }

    private func stopPreview() {
        previewSink = nil
        preview?.stop(); preview = nil
    }

    private func restartPreview() { stopPreview(); startPreview() }
}
