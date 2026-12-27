import AppKit
import AVFoundation
import Combine
import ScreenCaptureKit

/// The menu bar item: an `NSStatusItem` with a real `NSMenu`, so choosing an item always closes the menu
/// and the arrow keys, Return and Esc work. The menu is rebuilt each time it opens; while it is open,
/// the timer and the source lists update in place.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let ctl = RecorderController.shared
    private let store = SettingsStore.shared
    private let lib = Library.shared
    private var subs: Set<AnyCancellable> = []

    private var menuOpen = false
    private var stateWhenOpened: RecorderController.State = .idle
    private var refreshQueued = false
    private var lastButtonKey = ""

    // Items that change while the menu is open.
    private weak var stopItem: NSMenuItem?
    private weak var pauseItem: NSMenuItem?
    private weak var countdownItem: NSMenuItem?
    private weak var displayItem: NSMenuItem?
    private weak var windowMenu: NSMenu?
    private weak var displayMenu: NSMenu?

    override init() {
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        // AppKit keeps the item's position and visibility in the app's own defaults under this name, which
        // no suite can redirect; a profile gets its own name so a test run never moves the real app's icon.
        if let p = Profile.name { item.autosaveName = "MacRec-\(p)" }
        item.button?.imagePosition = .imageLeading
        item.button?.setAccessibilityLabel("MacRec")
        updateButton()
        // objectWillChange fires before the value changes, and often (mic level): coalesce onto the next turn
        // of the main queue, which also runs while the menu is tracking.
        ctl.objectWillChange.sink { [weak self] in self?.queueRefresh() }.store(in: &subs)
        lib.objectWillChange.sink { [weak self] in self?.queueRefresh() }.store(in: &subs)
        ctl.catalog.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refreshSources() } }
        }.store(in: &subs)
        Task { await ctl.catalog.refresh() }
    }

    private func queueRefresh() {
        guard !refreshQueued else { return }
        refreshQueued = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.refreshQueued = false
                self.updateButton()
                if self.menuOpen { self.updateOpenMenu() }
            }
        }
    }

    // MARK: Status item button

    private func updateButton() {
        guard let button = item.button else { return }
        let busy = lib.items.first { [.processing, .uploading, .downloading].contains($0.status) }
        let key: String
        switch ctl.state {
        case .idle:
            if let busy { key = "ring \(Int(busy.progress * 50))" } else { key = "idle" }
        case .countdown(let n): key = "countdown \(n)"
        case .recording, .finishing: key = "rec \(ctl.elapsedText)"
        case .paused: key = "paused \(ctl.elapsedText)"
        }
        guard key != lastButtonKey else { return }
        lastButtonKey = key

        switch ctl.state {
        case .idle:
            if let busy {
                button.image = Self.ring(busy.progress)
                button.toolTip = "MacRec — \(busy.status.label) \(Int(busy.progress * 100))%"
            } else {
                let img = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "MacRec")
                img?.isTemplate = true
                button.image = img
                button.toolTip = "MacRec"
            }
            button.attributedTitle = NSAttributedString(string: "")
        case .countdown(let n):
            button.image = Self.dot(.systemRed)
            button.attributedTitle = Self.timerTitle(" \(n)")
            button.toolTip = "MacRec — starting in \(n)"
        case .recording, .finishing:
            button.image = Self.dot(.systemRed)
            button.attributedTitle = Self.timerTitle(" " + ctl.elapsedText)
            button.toolTip = "MacRec — recording"
        case .paused:
            button.image = Self.dot(.systemOrange)
            button.attributedTitle = Self.timerTitle(" " + ctl.elapsedText)
            button.toolTip = "MacRec — paused"
        }
    }

    static func timerTitle(_ s: String) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)])
    }

    private static func dot(_ color: NSColor) -> NSImage {
        let img = NSImage(size: NSSize(width: 14, height: 16), flipped: false) { r in
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: r.midX - 5, y: r.midY - 5, width: 10, height: 10)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }

    /// A progress ring for processing and uploads; a template, so it follows the menu bar's colour.
    private static func ring(_ progress: Double) -> NSImage {
        let p = min(1, max(0.04, progress))
        let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            let c = NSPoint(x: r.midX, y: r.midY), radius: CGFloat = 6
            let track = NSBezierPath(ovalIn: NSRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
            track.lineWidth = 2
            NSColor.black.withAlphaComponent(0.25).setStroke(); track.stroke()
            let arc = NSBezierPath()
            arc.appendArc(withCenter: c, radius: radius, startAngle: 90, endAngle: 90 - 360 * p, clockwise: true)
            arc.lineWidth = 2; arc.lineCapStyle = .round
            NSColor.black.setStroke(); arc.stroke()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "MacRec, working"
        return img
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) { if menu === self.menu { rebuild() } }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        menuOpen = true
        stateWhenOpened = ctl.state
        Task { await ctl.catalog.refresh() }
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        menuOpen = false
    }

    private func updateOpenMenu() {
        // A recording started or stopped some other way (shortcut, HUD, disk full): the menu no longer fits, so close it.
        if !Self.sameKind(ctl.state, stateWhenOpened) { menu.cancelTracking(); return }
        stopItem?.attributedTitle = stopTitle()
        pauseItem?.title = ctl.state == .paused ? "Resume" : "Pause"
        pauseItem?.image = symbol(ctl.state == .paused ? "play.fill" : "pause.fill")
        if case .countdown(let n) = ctl.state { countdownItem?.title = "Starting in \(n)…" }
    }

    private static func sameKind(_ a: RecorderController.State, _ b: RecorderController.State) -> Bool {
        switch (a, b) {
        case (.idle, .idle), (.countdown, .countdown), (.finishing, .finishing): return true
        case (.recording, .recording), (.paused, .paused), (.recording, .paused), (.paused, .recording): return true
        default: return false
        }
    }

    // MARK: Building the menu

    private func rebuild() {
        menu.removeAllItems()
        stopItem = nil; pauseItem = nil; countdownItem = nil; displayItem = nil; windowMenu = nil; displayMenu = nil
        let s = store.s

        switch ctl.state {
        case .idle:
            let mode = s.captureMode
            let disp = add("Record Display", #selector(recordDisplay), symbol: "record.circle")
            if mode == .display { shortcut(disp, s.recordShortcut) }
            let win = add("Record Window", nil, symbol: "macwindow")
            let wm = NSMenu(); win.submenu = wm; windowMenu = wm
            fillWindowMenu(wm)
            let reg = add("Record Region…", #selector(recordRegion), symbol: "rectangle.dashed")
            if mode == .region { shortcut(reg, s.recordShortcut) }
        case .countdown(let n):
            countdownItem = add("Starting in \(n)…", nil, symbol: "timer", enabled: false)
            shortcut(add("Cancel", #selector(cancelCountdown), symbol: "xmark"), s.recordShortcut)
        case .recording, .paused:
            let stop = add("Stop", #selector(stopRecording), symbol: "stop.fill")
            stop.attributedTitle = stopTitle()
            shortcut(stop, s.recordShortcut); stopItem = stop
            let pause = add(ctl.state == .paused ? "Resume" : "Pause", #selector(togglePause),
                            symbol: ctl.state == .paused ? "play.fill" : "pause.fill")
            shortcut(pause, s.pauseShortcut); pauseItem = pause
        case .finishing:
            add("Saving the recording…", nil, symbol: "hourglass", enabled: false)
        }

        addProblems()
        menu.addItem(.separator())

        let editable = !ctl.isActive
        let d = add(displayTitle(), nil, symbol: "display", enabled: editable)
        let dm = NSMenu(); d.submenu = dm; displayItem = d; displayMenu = dm
        fillDisplayMenu(dm)
        let m = add(micTitle(), nil, symbol: s.recordMic ? "mic" : "mic.slash", enabled: editable)
        m.submenu = micMenu()
        let sys = add("System Audio", #selector(toggleSystemAudio), symbol: "speaker.wave.2", enabled: editable)
        sys.state = s.recordSystemAudio ? .on : .off
        let cam = add("Camera Bubble", #selector(toggleCamera), symbol: "person.crop.circle", enabled: editable)
        cam.state = s.cameraBubble ? .on : .off
        menu.addItem(.separator())

        let recent = add("Recent", nil, symbol: "clock")
        recent.submenu = recentMenu()
        let open = add("Open MacRec", #selector(openLibrary), symbol: "film.stack")
        open.keyEquivalent = "o"; open.keyEquivalentModifierMask = .command
        let settings = add("Settings…", #selector(openSettings), symbol: "gearshape")
        settings.keyEquivalent = ","; settings.keyEquivalentModifierMask = .command
        menu.addItem(.separator())
        let quit = add("Quit MacRec", #selector(quit), symbol: nil)
        quit.keyEquivalent = "q"; quit.keyEquivalentModifierMask = .command
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector?, symbol: String?, enabled: Bool = true, to m: NSMenu? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        if let symbol { i.image = self.symbol(symbol) }
        i.isEnabled = enabled
        (m ?? menu).addItem(i)
        return i
    }

    private func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    /// The record and pause shortcuts are global (HotKeys); showing them on the items tells people they exist.
    /// They come from Settings, and the menu is rebuilt each time it opens, so a changed shortcut shows at once.
    private func shortcut(_ i: NSMenuItem, _ sc: Shortcut) {
        i.keyEquivalent = sc.menuKeyEquivalent; i.keyEquivalentModifierMask = sc.menuModifiers
    }

    private func stopTitle() -> NSAttributedString {
        let t = NSMutableAttributedString(string: "Stop  ")
        t.append(NSAttributedString(string: ctl.elapsedText, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        return t
    }

    // MARK: Sources

    private func refreshSources() {
        guard menuOpen else { return }
        if let wm = windowMenu { fillWindowMenu(wm) }
        if let dm = displayMenu { fillDisplayMenu(dm) }
        displayItem?.title = displayTitle()
    }

    private func fillWindowMenu(_ wm: NSMenu) {
        wm.removeAllItems()
        let windows = ctl.catalog.windows
        if windows.isEmpty {
            add(ScreenPermission.granted ? "No windows to record" : "Allow Screen Recording to list windows", nil, symbol: nil, enabled: false, to: wm)
            return
        }
        for w in windows {
            let i = add(SourceCatalog.name(w), #selector(recordWindow(_:)), symbol: nil, to: wm)
            i.representedObject = NSNumber(value: w.windowID)
            if let pid = w.owningApplication?.processID, let icon = NSRunningApplication(processIdentifier: pid)?.icon {
                icon.size = NSSize(width: 16, height: 16); i.image = icon
            }
            if store.s.captureMode == .window, w.windowID == ctl.selectedWindowID { shortcut(i, store.s.recordShortcut) }
        }
    }

    private var currentDisplay: SCDisplay? {
        ctl.catalog.displays.first { $0.displayID == ctl.selectedDisplayID } ?? ctl.catalog.displays.first
    }

    private func displayTitle() -> String {
        guard let d = currentDisplay else { return "Display" }
        return "Display: " + Self.screenName(d.displayID)
    }

    private static func screenName(_ id: CGDirectDisplayID) -> String {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id }?.localizedName
            ?? "Display \(id)"
    }

    private func fillDisplayMenu(_ dm: NSMenu) {
        dm.removeAllItems()
        let displays = ctl.catalog.displays
        if displays.isEmpty {
            add(ScreenPermission.granted ? "No displays found" : "Allow Screen Recording to list displays", nil, symbol: nil, enabled: false, to: dm)
            return
        }
        let current = currentDisplay?.displayID
        for d in displays {
            let i = add(SourceCatalog.name(d), #selector(pickDisplay(_:)), symbol: nil, to: dm)
            i.representedObject = NSNumber(value: d.displayID)
            i.state = d.displayID == current ? .on : .off
        }
    }

    // MARK: Microphone

    private static func microphones() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }

    private func micTitle() -> String {
        let s = store.s
        guard s.recordMic else { return "Microphone: Off" }
        if let id = s.micDeviceId, let d = AVCaptureDevice(uniqueID: id) { return "Microphone: " + d.localizedName }
        return "Microphone: " + (AVCaptureDevice.default(for: .audio)?.localizedName ?? "Default")
    }

    private func micMenu() -> NSMenu {
        let mm = NSMenu()
        mm.autoenablesItems = false
        let s = store.s
        let defaultName = AVCaptureDevice.default(for: .audio)?.localizedName
        let def = add(defaultName.map { "System Default (\($0))" } ?? "System Default", #selector(pickMic(_:)), symbol: nil, to: mm)
        def.representedObject = "default"
        let chosenConnected = s.micDeviceId.flatMap { AVCaptureDevice(uniqueID: $0) } != nil
        def.state = s.recordMic && !chosenConnected ? .on : .off
        let devices = Self.microphones()
        if !devices.isEmpty { mm.addItem(.separator()) }
        for d in devices {
            let i = add(d.localizedName, #selector(pickMic(_:)), symbol: nil, to: mm)
            i.representedObject = d.uniqueID
            i.state = s.recordMic && s.micDeviceId == d.uniqueID ? .on : .off
        }
        mm.addItem(.separator())
        let off = add("Off", #selector(pickMic(_:)), symbol: nil, to: mm)
        off.representedObject = "off"
        off.state = s.recordMic ? .off : .on
        return mm
    }

    // MARK: Recent

    private func recentMenu() -> NSMenu {
        let rm = NSMenu()
        rm.autoenablesItems = false
        let items = lib.items.prefix(5)
        if items.isEmpty { add("No recordings yet", nil, symbol: nil, enabled: false, to: rm); return rm }
        for r in items {
            let title = "\(r.title) · \(RecorderController.format(r.duration)) · \(r.status.label)"
            let i = add(title, #selector(openRecent(_:)), symbol: nil, to: rm)
            i.representedObject = r.id.uuidString
            i.toolTip = r.shareLink != nil ? "Copy the link" : "Show in Finder"
        }
        return rm
    }

    // MARK: Problems

    private struct Problem { var text: String; var fix: String?; var fixURL: String? }

    private func problems() -> [Problem] {
        var out: [Problem] = []
        let s = store.s
        let screenOK = ScreenPermission.granted
        if !screenOK {
            out.append(Problem(text: "Screen Recording access is off", fix: "Fix…", fixURL: Pane.screen))
        }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if s.recordMic, mic == .denied || mic == .restricted {
            out.append(Problem(text: "Microphone access is off", fix: "Fix…", fixURL: Pane.microphone))
        }
        let cam = AVCaptureDevice.authorizationStatus(for: .video)
        if s.cameraBubble, cam == .denied || cam == .restricted {
            out.append(Problem(text: "Camera access is off", fix: "Fix…", fixURL: Pane.camera))
        }
        if let e = ctl.lastError, !(e.contains("Screen Recording") && !screenOK) {
            if e.contains("Screen Recording") { out.append(Problem(text: e, fix: "Fix…", fixURL: Pane.screen)) }
            else if e.localizedCaseInsensitiveContains("disk space") { out.append(Problem(text: e, fix: "Fix…", fixURL: Pane.storage)) }
            else { out.append(Problem(text: e, fix: nil, fixURL: nil)) }
        }
        return out
    }

    private func addProblems() {
        let list = problems()
        guard !list.isEmpty else { return }
        menu.addItem(.separator())
        for p in list {
            let i = add("", nil, symbol: "exclamationmark.triangle", enabled: false)
            i.attributedTitle = NSAttributedString(string: Self.wrap(p.text, width: 46),
                                                   attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.secondaryLabelColor])
            i.toolTip = p.text
            if let fix = p.fix, let url = p.fixURL {
                let f = add(fix, #selector(openFix(_:)), symbol: nil)
                f.representedObject = url
                f.indentationLevel = 1
            }
        }
        if ctl.lastError != nil {
            add("Dismiss", #selector(dismissError), symbol: nil).indentationLevel = 1
        }
    }

    /// Menu item titles don't wrap; long errors get line breaks so the menu stays a sensible width.
    private static func wrap(_ s: String, width: Int) -> String {
        var lines: [String] = [], line = ""
        for word in s.split(separator: " ") {
            if !line.isEmpty, line.count + word.count + 1 > width { lines.append(line); line = "" }
            line += line.isEmpty ? String(word) : " " + word
        }
        if !line.isEmpty { lines.append(line) }
        return lines.joined(separator: "\n")
    }

    /// System Settings pages for the "Fix…" items.
    enum Pane {
        static let screen = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        static let microphone = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        static let camera = "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
        static let storage = "x-apple.systempreferences:com.apple.settings.Storage"
    }

    // MARK: Actions

    @objc private func recordDisplay() { Task { await ctl.start(mode: .display) } }
    @objc private func recordRegion() { ctl.region = nil; Task { await ctl.start(mode: .region) } }
    @objc private func recordWindow(_ sender: NSMenuItem) {
        guard let id = (sender.representedObject as? NSNumber)?.uint32Value else { return }
        ctl.selectedWindowID = CGWindowID(id)
        Task { await ctl.start(mode: .window) }
    }
    @objc private func stopRecording() { Task { await ctl.stop() } }
    @objc private func togglePause() { ctl.togglePause() }
    @objc private func cancelCountdown() { ctl.cancelCountdown() }

    @objc private func pickDisplay(_ sender: NSMenuItem) {
        guard let id = (sender.representedObject as? NSNumber)?.uint32Value else { return }
        ctl.selectedDisplayID = CGDirectDisplayID(id)
    }
    @objc private func pickMic(_ sender: NSMenuItem) {
        switch sender.representedObject as? String {
        case "off": store.s.recordMic = false
        case "default": store.s.recordMic = true; store.s.micDeviceId = nil
        case let id?: store.s.recordMic = true; store.s.micDeviceId = id
        case nil: break
        }
    }
    @objc private func toggleSystemAudio() { store.s.recordSystemAudio.toggle() }
    @objc private func toggleCamera() { store.s.cameraBubble.toggle() }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? String, let id = UUID(uuidString: s), let r = lib.get(id) else { return }
        if let link = r.shareLink {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link, forType: .string)
        } else if FileManager.default.fileExists(atPath: r.bestURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([r.bestURL])
        } else {
            AppRouter.openRecording(id)
        }
    }
    @objc private func openLibrary() { AppRouter.openLibrary() }
    @objc private func openSettings() { AppRouter.openSettings() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openFix(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? String, let url = URL(string: s) else { return }
        NSWorkspace.shared.open(url)
    }
    @objc private func dismissError() { ctl.lastError = nil }
}
