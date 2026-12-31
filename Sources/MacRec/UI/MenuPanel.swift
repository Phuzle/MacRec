import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

// MARK: Problems (shown in the panel and in the right-click menu)

@MainActor
enum MenuProblems {
    struct Problem: Hashable { var text: String; var fixURL: String? }

    /// System Settings pages for the Fix buttons.
    enum Pane {
        static let screen = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        static let microphone = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        static let camera = "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
        static let storage = "x-apple.systempreferences:com.apple.settings.Storage"
        static let freeUp = "macrec:free-up-space"
    }

    static func current(_ ctl: RecorderController, _ s: AppSettings) -> [Problem] {
        var out: [Problem] = []
        let screenOK = ScreenPermission.granted
        if !screenOK { out.append(Problem(text: "Screen Recording access is off", fixURL: Pane.screen)) }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if s.recordMic, mic == .denied || mic == .restricted {
            out.append(Problem(text: "Microphone access is off", fixURL: Pane.microphone))
        }
        let cam = AVCaptureDevice.authorizationStatus(for: .video)
        if s.cameraBubble, cam == .denied || cam == .restricted {
            out.append(Problem(text: "Camera access is off", fixURL: Pane.camera))
        }
        if let e = ctl.lastError, !(e.contains("Screen Recording") && !screenOK) {
            if e.contains("Screen Recording") { out.append(Problem(text: e, fixURL: Pane.screen)) }
            else if e.localizedCaseInsensitiveContains("disk space") || e.localizedCaseInsensitiveContains("disk is almost full") {
                out.append(Problem(text: e, fixURL: Pane.freeUp))
            }
            else { out.append(Problem(text: e, fixURL: nil)) }
        }
        return out
    }

    static func fix(_ s: String) {
        if s == Pane.freeUp { AppRouter.open(.freeUpSpace); return }
        guard let url = URL(string: s) else { return }
        if s == Pane.screen { fixScreenRecording(url); return }
        NSWorkspace.shared.open(url)
    }

    /// First time: the system prompt. After that, macOS often shows MacRec switched on while still refusing it,
    /// because the switch belongs to an earlier build (each unsigned build counts as a new app). Say how to fix that.
    private static func fixScreenRecording(_ url: URL) {
        if !Profile.defaults.bool(forKey: Permissions.askedScreenKey) {
            Profile.defaults.set(true, forKey: Permissions.askedScreenKey)
            if CGRequestScreenCaptureAccess() { return }
            NSWorkspace.shared.open(url); return
        }
        let a = NSAlert()
        a.messageText = "Screen Recording is still off for this copy of MacRec"
        a.informativeText = """
            If MacRec is already switched on in System Settings, that switch is for an earlier build. \
            In Screen & System Audio Recording, select MacRec, click − to remove it, then click + and choose \
            MacRec in Applications. Then reopen MacRec.
            """
        a.addButton(withTitle: "Open System Settings")
        a.addButton(withTitle: "Reopen MacRec")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        switch a.runModal() {
        case .alertFirstButtonReturn: NSWorkspace.shared.open(url)
        case .alertSecondButtonReturn: ScreenPermission.relaunch()
        default: break
        }
    }
}

// MARK: The panel window

/// A borderless panel that can take keys (for ⌘1–3, Return, Esc) without activating the app.
private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onEscape: () -> Void = {}
    override func cancelOperation(_ sender: Any?) { onEscape() }
}

/// The menu bar's glass panel: what to record, the inputs, Record, and the last recordings. It opens under the
/// status item and closes on a click elsewhere, Esc, or once something is chosen.
@MainActor
final class MenuPanel: NSObject {
    static let width: CGFloat = 340
    private var panel: KeyPanel?
    private var monitor: Any?
    private weak var anchor: NSStatusBarButton?
    var onClose: () -> Void = {}

    var isOpen: Bool { panel?.isVisible == true }

    func toggle(from button: NSStatusBarButton) { isOpen ? close() : open(from: button) }

    func open(from button: NSStatusBarButton) {
        anchor = button
        let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        p.level = .popUpMenu; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.appearance = NSAppearance(named: .darkAqua)
        p.hidesOnDeactivate = false
        p.onEscape = { [weak self] in self?.close() }
        let host = NSHostingView(rootView: MenuPanelView(close: { [weak self] in self?.close() },
                                                         resized: { [weak self] h in self?.fit(height: h) }))
        p.contentView = host
        panel = p
        fit(height: max(200, host.fittingSize.height))
        p.makeKeyAndOrderFront(nil)
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        guard let p = panel else { return }
        panel = nil
        p.orderOut(nil)
        onClose()
    }

    /// Keeps the panel's top edge just under the menu bar item as its content grows or shrinks.
    private func fit(height: CGFloat) {
        guard let p = panel, let button = anchor, let bw = button.window else { return }
        let b = bw.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = bw.screen ?? NSScreen.main
        let v = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = min(max(b.midX - Self.width / 2, v.minX + 8), v.maxX - Self.width - 8)
        let h = min(height, v.height - 16)
        p.setFrame(NSRect(x: x, y: b.minY - 6 - h, width: Self.width, height: h), display: true)
    }
}

// MARK: The panel's content

private struct HeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct MenuPanelView: View {
    var close: () -> Void
    var resized: (CGFloat) -> Void
    @ObservedObject private var ctl = RecorderController.shared
    @ObservedObject private var store = SettingsStore.shared
    @ObservedObject private var catalog = RecorderController.shared.catalog
    @ObservedObject private var disk = DiskWatch.shared
    @ObservedObject private var captions = LiveCaptions.shared
    /// Record, Cancel and Stop are one button moving between the panel's states.
    @Namespace private var morph

    /// A part of the panel that comes and goes: in from just above, out in place.
    private static let section = AnyTransition.asymmetric(insertion: .opacity.combined(with: .offset(y: -6)), removal: .opacity)

    /// What the panel shows, coarsely: a change of it animates the sections in and out.
    private var phase: Int {
        switch ctl.state {
        case .idle: 0
        case .countdown: 1
        case .recording, .paused: 2
        case .finishing: 3
        }
    }

    var body: some View {
        let problems = MenuProblems.current(ctl, store.s)
        VStack(alignment: .leading, spacing: 12) {
            header
            ForEach(problems, id: \.self) { problemRow($0).transition(Self.section) }
            Group {
                switch ctl.state {
                case .idle: VStack(alignment: .leading, spacing: 12) { idle }
                case .countdown(let n): countdown(n)
                case .recording, .paused: VStack(alignment: .leading, spacing: 12) { recording }
                case .finishing:
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Saving the recording…").foregroundStyle(.white.opacity(0.8))
                    }
                    .frame(maxWidth: .infinity, minHeight: 46).well(radius: 12)
                }
            }
            .transition(Self.section)
        }
        .animation(Motion.change(), value: phase)
        .animation(Motion.change(), value: problems)
        .padding(14)
        .frame(width: MenuPanel.width)
        .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
        .onPreferenceChange(HeightKey.self) { h in resized(h) }
        .glassPanel(radius: 18)
        .environment(\.colorScheme, .dark)
        .task { await catalog.refresh() }
    }

    // MARK: Header

    private var statusLine: String {
        switch ctl.state {
        case .idle: return store.s.countdown > 0 ? "Ready · \(store.s.countdown) s countdown" : "Ready"
        case .countdown(let n): return "Starting in \(n)…"
        case .recording: return "Recording"
        case .paused: return "Paused"
        case .finishing: return "Saving…"
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            BrandIcon().frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("MacRec").font(.system(size: 14, weight: .semibold))
                Text(statusLine).font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
            headerButton("square.grid.2x2", "Open MacRec (⌘O)") { close(); AppRouter.openLibrary() }
                .keyboardShortcut("o", modifiers: .command)
            headerButton("gearshape", "Settings (⌘,)") { close(); AppRouter.openSettings() }
                .keyboardShortcut(",", modifiers: .command)
            headerButton("ellipsis", "More") {
                PopupMenu.show([
                    .init(title: "Setup steps…", action: { close(); AppRouter.openWelcome() }),
                    .init(title: "", separator: true),
                    .init(title: "Quit MacRec", action: { NSApp.terminate(nil) }),
                ])
            }
        }
    }

    private func headerButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 30, height: 30)
        }
        .buttonStyle(RaisedButtonStyle(radius: 9))
        .help(help).accessibilityLabel(help)
    }

    private func problemRow(_ p: MenuProblems.Problem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 12))
                .padding(.top, 1)
            Text(p.text).font(.system(size: 12)).foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let url = p.fixURL {
                Button { close(); MenuProblems.fix(url) } label: {
                    Text("Fix…").font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).frame(height: 24)
                }
                .buttonStyle(RaisedButtonStyle(radius: 7))
                .fixedSize()
            } else if ctl.lastError == p.text {
                Button("Dismiss") { ctl.lastError = nil }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.25)))
    }

    // MARK: Idle

    @ViewBuilder private var idle: some View {
        HStack(spacing: 8) {
            sourceTile(.display, "Display", "display", "1")
            sourceTile(.window, "Window", "macwindow", "2")
            sourceTile(.region, "Region", "rectangle.dashed", "3")
        }
        .accessibilityElement(children: .contain).accessibilityLabel("What to record")
        sourceDetail
        inputs
        Button(action: record) {
            HStack(spacing: 9) {
                Circle().frame(width: 9, height: 9).matchedGeometryEffect(id: "glyph", in: morph)
                Text(recordLabel).font(.system(size: 14, weight: .semibold))
                if canRecord {
                    Text(store.s.recordShortcut.display).font(.system(size: 11, design: .monospaced)).opacity(0.65)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            .frame(maxWidth: .infinity).frame(height: 40)
        }
        .buttonStyle(RaisedButtonStyle(prominent: true, radius: 12))
        .matchedGeometryEffect(id: "record", in: morph)
        .disabled(!canRecord).opacity(canRecord ? 1 : 0.5)
        .keyboardShortcut(.defaultAction)
        diskNote.transition(Self.section)
    }

    /// Under Record: how long the space lasts at this display's rate, when that's under 15 minutes.
    @ViewBuilder private var diskNote: some View {
        if let r = disk.reading, r.level != .ok {
            HStack(spacing: 8) {
                Image(systemName: "internaldrive").font(.system(size: 11))
                Text(r.level == .full ? "Not enough space to record" : "\(DiskSpace.timeLeftText(r)) at this display's rate")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { close(); AppRouter.open(.freeUpSpace) } label: { Text("Free up space").font(.system(size: 12, weight: .medium)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.ember)
            }
            .foregroundStyle(r.level >= .veryLow ? Color.red.opacity(0.9) : Color.orange.opacity(0.95))
            .task { disk.checkIdle() }
        }
    }

    private func sourceTile(_ mode: CaptureMode, _ title: String, _ symbol: String, _ key: Character) -> some View {
        let on = store.s.captureMode == mode
        return Button { store.s.captureMode = mode } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 18, weight: .regular)).frame(height: 22)
                Text(title).font(.system(size: 12.5, weight: .medium))
                Text("⌘\(String(key))").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .foregroundStyle(on ? Color.white : Color.white.opacity(0.8))
            .background(on ? Theme.ember.opacity(0.13) : Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? Theme.ember : Color.white.opacity(0.08)))
            .shadow(color: on ? Theme.ember.opacity(0.25) : .clear, radius: 6)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .animation(Motion.change(Motion.fast), value: on)
        .keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        .accessibilityLabel("Record \(title.lowercased())")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var sourceDetail: some View {
        sourceDetailRow
            .id(store.s.captureMode)
            .transition(.opacity)
            .animation(Motion.change(Motion.fast), value: store.s.captureMode)
    }

    @ViewBuilder private var sourceDetailRow: some View {
        switch store.s.captureMode {
        case .display:
            pickerRow(displayName, enabled: catalog.displays.count > 1) {
                PopupMenu.show(catalog.displays.map { d in
                    .init(title: SourceCatalog.name(d), checked: d.displayID == currentDisplay?.displayID,
                          action: { ctl.selectedDisplayID = d.displayID })
                }, title: "Display")
            }
        case .window:
            pickerRow(windowName ?? "Choose a window…", enabled: true) {
                let ws = catalog.windows
                PopupMenu.show(ws.isEmpty
                    ? [.init(title: ScreenPermission.granted ? "No windows to record" : "Allow Screen Recording to list windows", enabled: false)]
                    : ws.map { w in .init(title: SourceCatalog.name(w), checked: w.windowID == ctl.selectedWindowID,
                                          action: { ctl.selectedWindowID = w.windowID }) },
                    title: "Window")
            }
        case .region:
            HStack {
                Text(ctl.region.map { "Last area: \(Int($0.rect.width)) × \(Int($0.rect.height))" } ?? "Drag to pick an area when you record")
                    .font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.8))
                Spacer(minLength: 0)
                if ctl.region != nil {
                    Button("Pick again") { ctl.region = nil }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.emberText)
                }
            }
            .padding(.horizontal, 12).frame(height: 34).well(radius: 10)
        }
    }

    private func pickerRow(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if enabled { Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.secondaryText) }
            }
            .padding(.horizontal, 12).frame(height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.9))
        .well(radius: 10)
        .disabled(!enabled)
    }

    private var currentDisplay: SCDisplay? {
        catalog.displays.first { $0.displayID == ctl.selectedDisplayID } ?? catalog.displays.first
    }
    private var displayName: String {
        guard let d = currentDisplay else { return ScreenPermission.granted ? "Display" : "Allow Screen Recording to list displays" }
        return NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == d.displayID }?
            .localizedName ?? SourceCatalog.name(d)
    }
    private var windowName: String? {
        catalog.windows.first { $0.windowID == ctl.selectedWindowID }.map(SourceCatalog.name)
    }

    private var canRecord: Bool { store.s.captureMode != .window || windowName != nil }
    private var recordLabel: String {
        switch store.s.captureMode {
        case .display: return "Record display"
        case .window: return windowName == nil ? "Choose a window first" : "Record window"
        case .region: return "Record region"
        }
    }

    private func record() {
        guard canRecord else { return }
        close()
        Task { await ctl.start(mode: store.s.captureMode) }
    }

    // MARK: Inputs (also while recording: switch mic and camera without stopping)

    private var inputs: some View {
        let s = store.s
        let micOff = ctl.micIsOff
        let camOn = ctl.isActive ? ctl.cameraShown : s.cameraBubble
        return VStack(spacing: 0) {
            inputRow(micOff ? "mic.slash" : "mic", "Microphone", micOff ? "Off" : InputDevices.micName(s)) {
                PopupMenu.show(PopupMenu.microphone(ctl), title: "Microphone")
            } trailing: {
                if ctl.state == .recording && !micOff { LevelBars(level: ctl.micLevel) }
            }
            if LiveCaptions.available {
                Divider().overlay(Color.white.opacity(0.06))
                captionsRow
            }
            Divider().overlay(Color.white.opacity(0.06))
            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.2").font(.system(size: 13)).frame(width: 18)
                Text("System audio").font(.system(size: 12.5))
                Spacer(minLength: 0)
                Toggle("System audio", isOn: $store.s.recordSystemAudio).labelsHidden().toggleStyle(.switch)
                    .controlSize(.small).tint(Theme.ember).disabled(ctl.isActive)
            }
            .padding(.horizontal, 12).frame(height: 40)
            Divider().overlay(Color.white.opacity(0.06))
            inputRow(camOn ? "video" : "video.slash", "Camera bubble", camOn ? InputDevices.cameraName(s) : "Off") {
                PopupMenu.show(PopupMenu.camera(ctl), title: "Camera")
            } trailing: { EmptyView() }
        }
        .well(radius: 12)
    }

    /// Live captions in the HUD; can be switched mid-recording. Says when the speech model is downloading, before the
    /// recording rather than during it.
    private var captionsRow: some View {
        let on = store.s.liveCaptions
        return HStack(spacing: 10) {
            Image(systemName: on ? "captions.bubble.fill" : "captions.bubble").font(.system(size: 13)).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text("Live captions").font(.system(size: 12.5))
                Text(captionsDetail(on)).font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 0)
            Toggle("Live captions", isOn: Binding(get: { store.s.liveCaptions }, set: { captions.setOn($0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.ember)
        }
        .padding(.horizontal, 12).frame(height: 46)
        .onAppear { if on, case .unknown = captions.model { captions.prepare() } }
    }

    private func captionsDetail(_ on: Bool) -> String {
        guard on else { return "Off" }
        switch captions.model {
        case .downloading(let p): return "Downloading the speech model… \(Int((p * 100).rounded()))%"
        case .checking: return "Checking the speech model…"
        case .failed(let why): return why
        case .ready(let l): return "In the HUD, never in the video · \(Locale.current.localizedString(forIdentifier: l) ?? l)"
        case .unknown: return "In the HUD, never in the video"
        }
    }

    private func inputRow<T: View>(_ symbol: String, _ title: String, _ value: String, action: @escaping () -> Void,
                                   @ViewBuilder trailing: () -> T) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13)).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12.5))
                    Text(value).font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
                Spacer(minLength: 0)
                trailing()
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.secondaryText)
            }
            .padding(.horizontal, 12).frame(height: 46).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.92))
        .accessibilityLabel("\(title): \(value)")
    }

    // MARK: Countdown and recording

    private func countdown(_ n: Int) -> some View {
        HStack(spacing: 12) {
            Text("\(n)").font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit()).frame(width: 36)
                .contentTransition(.numericText(countsDown: true))
                .animation(Motion.change(), value: n)
            Text("Starting…").foregroundStyle(.white.opacity(0.75))
            Spacer(minLength: 0)
            Button("Cancel") { ctl.cancelCountdown() }
                .buttonStyle(RaisedButtonStyle()).frame(height: 32).font(.system(size: 13, weight: .medium))
                .matchedGeometryEffect(id: "record", in: morph)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 14).frame(height: 56).well(radius: 12)
    }

    @ViewBuilder private var recording: some View {
        let paused = ctl.state == .paused
        HStack(spacing: 10) {
            RecordLight(paused: paused, size: 11)
            Text(ctl.elapsedText).font(.system(size: 24, weight: .medium, design: .monospaced).monospacedDigit())
                .foregroundStyle(.white.opacity(paused ? 0.55 : 1))
                .contentTransition(.numericText())
                .animation(Motion.change(), value: ctl.elapsedText)
                .animation(Motion.change(), value: paused)
            Spacer(minLength: 0)
            Button { ctl.togglePause() } label: {
                Image(systemName: paused ? "play.fill" : "pause.fill").font(.system(size: 12, weight: .bold)).frame(width: 36, height: 34)
                    .contentTransition(Motion.reduced ? .identity : .symbolEffect(.replace))
                    .animation(Motion.change(Motion.fast), value: paused)
            }
            .buttonStyle(RaisedButtonStyle()).help(paused ? "Resume" : "Pause").accessibilityLabel(paused ? "Resume" : "Pause")
            Button { close(); Task { await ctl.stop() } } label: {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).frame(width: 9, height: 9).matchedGeometryEffect(id: "glyph", in: morph)
                    Text("Stop").font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 12).frame(height: 34)
            }
            .buttonStyle(RaisedButtonStyle(prominent: true))
            .matchedGeometryEffect(id: "record", in: morph)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.leading, 14).padding(.trailing, 8).frame(height: 54).well(radius: 12)
        inputs
    }
}

/// MacRec's icon, drawn: a ring and the ember dot on a dark tile.
struct BrandIcon: View {
    var body: some View {
        GeometryReader { g in
            let s = g.size.width
            ZStack {
                RoundedRectangle(cornerRadius: s * 0.23, style: .continuous).fill(Color(white: 0.12))
                Circle().stroke(Color.white, lineWidth: s * 0.065).frame(width: s * 0.53, height: s * 0.53)
                Circle().fill(Theme.ember).frame(width: s * 0.28, height: s * 0.28)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A small live mic meter.
struct LevelBars: View {
    var level: Float
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<10, id: \.self) { i in
                let on = Float(i) / 10 < level
                RoundedRectangle(cornerRadius: 1)
                    .fill(on ? Theme.ember : Color.white.opacity(0.15))
                    .frame(width: 3, height: 4 + CGFloat(i))
            }
        }
        // Bars light and dim smoothly instead of blinking.
        .animation(Motion.reduced ? nil : .linear(duration: 0.1), value: level)
        .accessibilityHidden(true)
    }
}
