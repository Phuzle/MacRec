import AppKit
import SwiftUI
import Combine
// AVCaptureSession predates Sendable; Apple documents starting and stopping it off the main thread.
@preconcurrency import AVFoundation

// MARK: Region selection

final class RegionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

final class RegionView: NSView {
    var onDone: ((CGRect?) -> Void)?
    private var start: NSPoint?
    private var current: NSRect = .zero
    /// The selection's outline, a layer of its own so it can spring when the selection lands.
    private let outline = CAShapeLayer()
    /// Answered once: the window still takes events while it fades out.
    private var finished = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        outline.fillColor = nil
        outline.strokeColor = NSColor.systemRed.cgColor
        outline.lineWidth = 2
        layer?.addSublayer(outline)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with e: NSEvent) {
        guard !finished else { return }
        start = convert(e.locationInWindow, from: nil); current = .zero; place(); needsDisplay = true
    }
    override func mouseDragged(with e: NSEvent) {
        guard let s = start, !finished else { return }
        let p = convert(e.locationInWindow, from: nil)
        current = NSRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
        place()
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        guard !finished else { return }
        guard current.width > 40, current.height > 40 else { finish(nil); return }
        let r = current
        finished = true
        guard !Motion.reduced else { onDone?(r); return }
        // The selection lands: its outline overshoots a touch and settles, then the window goes.
        let spring = CASpringAnimation(keyPath: "transform.scale")
        spring.fromValue = 1.035; spring.toValue = 1
        spring.mass = 1; spring.stiffness = 420; spring.damping = 16
        spring.duration = spring.settlingDuration
        outline.add(spring, forKey: "snap")
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.base) { [weak self] in self?.onDone?(r) }
    }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { finish(nil) } }

    private func finish(_ r: CGRect?) {
        guard !finished else { return }
        finished = true
        onDone?(r)
    }

    /// Moves the outline to the selection, at once (no implicit layer animation while dragging).
    private func place() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        outline.frame = current
        outline.path = current.width > 0 ? CGPath(rect: CGRect(origin: .zero, size: current.size), transform: nil) : nil
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill(); bounds.fill()
        guard current.width > 0 else {
            let t = "Drag to select the area to record  •  Esc to cancel" as NSString
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 18, weight: .medium), .foregroundColor: NSColor.white]
            let sz = t.size(withAttributes: a)
            t.draw(at: NSPoint(x: bounds.midX - sz.width / 2, y: bounds.midY), withAttributes: a)
            return
        }
        NSColor.clear.setFill(); current.fill(using: .copy)
        let label = "\(Int(current.width)) × \(Int(current.height))" as NSString
        label.draw(at: NSPoint(x: current.minX + 6, y: current.maxY + 6),
                   withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white])
    }
}

@MainActor
enum RegionSelector {
    /// Returns the screen under the cursor and the chosen rect in that screen's local, top-left-origin points.
    static func select() async -> (screen: NSScreen, rect: CGRect)? {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return nil }
        return await withCheckedContinuation { cont in
            let win = RegionWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            win.level = .screenSaver; win.isOpaque = false; win.backgroundColor = .clear
            win.sharingType = .none; win.ignoresMouseEvents = false; win.hasShadow = false
            let v = RegionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.onDone = { r in
                win.ignoresMouseEvents = true
                Motion.fadeOut(win)
                if let r { cont.resume(returning: (screen, CGRect(x: r.minX, y: screen.frame.height - r.maxY, width: r.width, height: r.height))) }
                else { cont.resume(returning: nil) }
            }
            win.contentView = v
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil); win.makeFirstResponder(v)
            Motion.fadeIn(win)
        }
    }
}

// MARK: HUD (hidden from recordings via sharingType = .none)

/// The floating recording controls. Drag them anywhere outside the menu bar; shrink them to a dot, which docks to
/// the nearest side of the screen and opens again on a click. Both remember where they were left, per Mac (and per
/// `MACREC_PROFILE`), and whether the dot was chosen. With live captions on, a chevron grows the controls into a
/// caption strip below them; the top edge stays put, and the whole of it stays clear of the menu bar and Dock.
@MainActor
final class HUDPanel: NSObject, NSWindowDelegate {
    /// The controls alone. On macOS 26 a little wider, for the CC button.
    static let size = NSSize(width: LiveCaptions.available ? 556 : 520, height: 64)
    /// The caption strip's height, under the controls.
    static let stripHeight: CGFloat = 50
    static let dotSize = NSSize(width: 46, height: 46)
    private static let originKey = "macrec.hudOrigin", dotOriginKey = "macrec.hudDotOrigin", dotKey = "macrec.hudDot"
    private var panel: NSPanel?
    private var saveWork: DispatchWorkItem?
    private weak var ctl: RecorderController?
    private(set) var isDot = false
    private var stripWatch: AnyCancellable?
    /// Whether the controls are in: they scale up as they come and down as they go.
    private var presence = HUDPresence()
    /// The caption strip is showing: captions on, the strip open, while recording or paused.
    private var stripShown = false
    private var height: CGFloat { stripShown ? Self.size.height + Self.stripHeight : Self.size.height }

    func show(_ ctl: RecorderController) {
        self.ctl = ctl
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.sharingType = .none
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.appearance = NSAppearance(named: .darkAqua)
            p.delegate = self
            panel = p
            presence = HUDPresence()
            isDot = Profile.defaults.bool(forKey: Self.dotKey)
            stripShown = Self.wantsStrip(on: SettingsStore.shared.s.liveCaptions, open: LiveCaptions.shared.expanded, state: ctl.state)
            layout()
            watchStrip(ctl)
        }
        panel?.orderFrontRegardless()
    }

    static func wantsStrip(on: Bool, open: Bool, state: RecorderController.State) -> Bool {
        LiveCaptions.available && on && open && (state == .recording || state == .paused)
    }

    /// Grows or shrinks the panel as the strip comes and goes. The values come before they're stored ($ publishers
    /// send on willSet), so they're used as given.
    private func watchStrip(_ ctl: RecorderController) {
        stripWatch = Publishers.CombineLatest3(SettingsStore.shared.$s.map(\.liveCaptions).removeDuplicates(),
                                               LiveCaptions.shared.$expanded.removeDuplicates(), ctl.$state.removeDuplicates())
            .map { Self.wantsStrip(on: $0, open: $1, state: $2) }
            .removeDuplicates()
            .sink { [weak self] shown in self?.setStrip(shown) }
    }

    private func setStrip(_ shown: Bool) {
        guard shown != stripShown else { return }
        stripShown = shown
        guard let p = panel, !isDot else { return }
        saveWork?.cancel(); saveWork = nil
        let f = p.frame
        let target = NSRect(x: f.minX, y: f.maxY - height, width: Self.size.width, height: height)
        let o = Self.clamped(target)
        p.setFrame(NSRect(origin: o, size: target.size), display: true, animate: !Motion.reduced)
        saveOrigin(o, height: target.height)
    }

    func hide() {
        stripWatch = nil
        saveWork?.cancel(); saveWork = nil
        guard let p = panel else { return }
        p.delegate = nil; panel = nil
        p.ignoresMouseEvents = true
        withAnimation(Motion.leave()) { presence.shown = false }
        Motion.fadeOut(p)
    }

    func setDot(_ on: Bool) {
        guard on != isDot else { return }
        saveWork?.cancel(); saveWork = nil
        isDot = on
        Profile.defaults.set(on, forKey: Self.dotKey)
        layout()
    }

    private func layout() {
        guard let p = panel, let ctl else { return }
        presence.shown = Motion.reduced
        if isDot {
            p.contentView = NSHostingView(rootView: HUDDot(ctl: ctl, onOpen: { [weak self] in self?.setDot(false) },
                                                           onMoved: { [weak self] in self?.settle() })
                .modifier(HUDAppear(presence: presence, anchor: .center)))
            p.setFrame(NSRect(origin: Self.restoredOrigin(dot: true), size: Self.dotSize), display: true)
        } else {
            p.contentView = NSHostingView(rootView: HUDView(ctl: ctl, onShrink: { [weak self] in self?.setDot(true) })
                .modifier(HUDAppear(presence: presence, anchor: .top)))
            let size = NSSize(width: Self.size.width, height: height)
            p.setFrame(NSRect(origin: Self.restoredOrigin(dot: false, height: size.height), size: size), display: true)
        }
        // In: the window fades up while the controls (or the dot) grow to size.
        Motion.fadeIn(p)
        let presence = presence
        DispatchQueue.main.async { withAnimation(Motion.enter()) { presence.shown = true } }
    }

    // Moves arrive many times during a drag; settle (keep clear of the menu bar, dock the dot, save) once it stops.
    nonisolated func windowDidMove(_ notification: Notification) {
        MainActor.assumeIsolated {
            guard !isDot else { return }   // the dot settles itself when the mouse is let go
            saveWork?.cancel()
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.settle() } }
            saveWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
        }
    }

    private func settle() {
        guard let p = panel else { return }
        var o = Self.clamped(p.frame)
        if isDot { o = Self.docked(NSRect(origin: o, size: p.frame.size)) }
        if o != p.frame.origin {
            if Motion.reduced { p.setFrameOrigin(o) }
            else {
                NSAnimationContext.runAnimationGroup { c in
                    c.duration = Motion.base; c.timingFunction = Motion.enterCurve
                    p.animator().setFrameOrigin(o)
                }
            }
        }
        if isDot { Profile.defaults.set(NSStringFromPoint(o), forKey: Self.dotOriginKey) }
        else { saveOrigin(o, height: p.frame.height) }
    }

    /// The HUD's place is saved as where the controls alone would sit (same top edge), so it comes back in the same
    /// place with the strip open or closed.
    private func saveOrigin(_ o: NSPoint, height h: CGFloat) {
        Profile.defaults.set(NSStringFromPoint(NSPoint(x: o.x, y: o.y + h - Self.size.height)), forKey: Self.originKey)
    }

    private static func restoredOrigin(dot: Bool, height: CGFloat? = nil) -> NSPoint {
        let size = dot ? dotSize : NSSize(width: size.width, height: height ?? size.height)
        if let s = Profile.defaults.string(forKey: dot ? dotOriginKey : originKey) {
            var o = NSPointFromString(s)
            if !dot { o.y -= size.height - Self.size.height }   // saved for the controls alone: keep the top edge
            let r = NSRect(origin: o, size: size)
            return dot ? docked(NSRect(origin: clamped(r), size: size)) : clamped(r)
        }
        let v = (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // First time: the HUD at the top centre, just below the menu bar; the dot on the right edge, a third down.
        return dot ? NSPoint(x: v.maxX - size.width - 10, y: v.maxY - v.height / 3)
                   : NSPoint(x: v.midX - size.width / 2, y: v.maxY - size.height - 12)
    }

    private static func screen(for r: NSRect) -> NSScreen? {
        let overlap = { (s: NSScreen) -> CGFloat in let i = s.frame.intersection(r); return i.isNull ? 0 : i.width * i.height }
        return NSScreen.screens.max(by: { overlap($0) < overlap($1) }).flatMap({ overlap($0) > 0 ? $0 : nil }) ?? NSScreen.screens.first
    }

    /// Keeps the whole window on one screen and out of the menu bar and Dock (`visibleFrame` leaves both out).
    private static func clamped(_ r: NSRect) -> NSPoint {
        guard let screen = screen(for: r) else { return r.origin }
        return clamped(r, in: screen.visibleFrame)
    }

    /// `r` moved as little as it takes to sit inside `visible`, 6 pt in from its edges. (Were it taller than the
    /// space, its top would stay in: the menu bar matters more than the Dock.)
    static func clamped(_ r: NSRect, in visible: NSRect) -> NSPoint {
        let v = visible.insetBy(dx: 6, dy: 6)
        return NSPoint(x: min(max(r.minX, v.minX), v.maxX - r.width),
                       y: min(max(r.minY, v.minY), v.maxY - r.height))
    }

    /// The dot sits against the nearer side of its screen.
    static func docked(_ r: NSRect) -> NSPoint {
        guard let v = screen(for: r)?.visibleFrame else { return r.origin }
        let x = r.midX < v.midX ? v.minX + 10 : v.maxX - r.width - 10
        return NSPoint(x: x, y: r.minY)
    }
}

/// Whether the HUD's content is in, for its scale as it comes and goes.
@MainActor
final class HUDPresence: ObservableObject {
    @Published var shown = false
}

/// The HUD (or the dot) grows from a little smaller as it comes, and shrinks a touch as it goes; the window's fade
/// does the rest. Nothing with Reduce motion.
private struct HUDAppear: ViewModifier {
    @ObservedObject var presence: HUDPresence
    var anchor: UnitPoint
    func body(content: Content) -> some View {
        content.scaleEffect(presence.shown ? 1 : 0.94, anchor: anchor)
    }
}

/// Drags the window from anywhere the SwiftUI controls don't take the click.
private struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

/// The dot's mouse handling: drag to move it, a click (no drag) to open the HUD. Also a button for VoiceOver.
private struct DotGestureArea: NSViewRepresentable {
    var label: String
    var onClick: () -> Void
    var onMoved: () -> Void
    final class V: NSView {
        var onClick: () -> Void = {}, onMoved: () -> Void = {}
        private var start: NSPoint?, origin: NSPoint?, moved = false
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with e: NSEvent) { start = NSEvent.mouseLocation; origin = window?.frame.origin; moved = false }
        override func mouseDragged(with e: NSEvent) {
            guard let start, let origin, let w = window else { return }
            let p = NSEvent.mouseLocation
            if abs(p.x - start.x) + abs(p.y - start.y) > 3 { moved = true; NSCursor.closedHand.set() }
            if moved { w.setFrameOrigin(NSPoint(x: origin.x + p.x - start.x, y: origin.y + p.y - start.y)) }
        }
        override func mouseUp(with e: NSEvent) {
            defer { start = nil; origin = nil }
            if moved { onMoved() } else { onClick() }
        }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .button }
        override func accessibilityPerformPress() -> Bool { onClick(); return true }
    }
    func makeNSView(context: Context) -> V { let v = V(); update(v); return v }
    func updateNSView(_ v: V, context: Context) { update(v) }
    private func update(_ v: V) { v.onClick = onClick; v.onMoved = onMoved; v.setAccessibilityLabel(label); v.toolTip = label }
}

/// The HUD shrunk: a glowing record light. Drag it anywhere; it docks to the nearest side. Click to open.
struct HUDDot: View {
    @ObservedObject var ctl: RecorderController
    var onOpen: () -> Void
    var onMoved: () -> Void
    var body: some View {
        ZStack {
            if case .countdown(let n) = ctl.state {
                Text("\(n)").font(.system(size: 18, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(.white)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(Motion.change(), value: n)
            } else {
                RecordLight(paused: ctl.state == .paused, size: 14)
            }
        }
        .frame(width: HUDPanel.dotSize.width, height: HUDPanel.dotSize.height)
        .glassPanel(radius: HUDPanel.dotSize.width / 2)
        .overlay(DotGestureArea(label: "Recording \(ctl.elapsedText). Click to show the controls; drag to move.",
                                onClick: onOpen, onMoved: onMoved))
        .environment(\.colorScheme, .dark)
    }
}

/// A menu that opens under the pointer from a SwiftUI button (NSMenu: arrow keys, checkmarks, separators).
@MainActor
enum PopupMenu {
    struct Item { var title: String; var checked = false; var enabled = true; var separator = false; var action: () -> Void = {} }
    final class Handler: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }
    static func show(_ items: [Item], title: String? = nil) {
        let m = NSMenu(); m.autoenablesItems = false
        var handlers: [Handler] = []
        if let title { let t = NSMenuItem(title: title, action: nil, keyEquivalent: ""); t.isEnabled = false; m.addItem(t) }
        for it in items {
            if it.separator { m.addItem(.separator()); continue }
            let h = Handler(it.action); handlers.append(h)
            let mi = NSMenuItem(title: it.title, action: #selector(Handler.fire), keyEquivalent: "")
            mi.target = h; mi.state = it.checked ? .on : .off; mi.isEnabled = it.enabled
            mi.representedObject = h   // keeps the handler alive while the menu is up
            m.addItem(mi)
        }
        m.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        _ = handlers
    }

    /// The microphone choices; mid-recording they switch without stopping.
    static func microphone(_ ctl: RecorderController) -> [Item] {
        let s = SettingsStore.shared.s
        if ctl.micTrackMissing {
            return [Item(title: "The mic was off when this recording started", enabled: false)]
        }
        let off = ctl.micIsOff
        let devices = InputDevices.microphones()
        let chosen = s.micDeviceId.flatMap { id in devices.first { $0.uniqueID == id } }
        var items = [Item(title: "System default", checked: !off && chosen == nil, action: { ctl.chooseMic(nil) })]
        if !devices.isEmpty { items.append(Item(title: "", separator: true)) }
        for d in devices {
            items.append(Item(title: d.localizedName, checked: !off && chosen?.uniqueID == d.uniqueID, action: { ctl.chooseMic(d.uniqueID) }))
        }
        items.append(Item(title: "", separator: true))
        items.append(Item(title: ctl.engineLive ? "Off (silence until switched back)" : "Off", checked: off, action: { ctl.micOff() }))
        return items
    }

    static func camera(_ ctl: RecorderController) -> [Item] {
        let s = SettingsStore.shared.s
        let on = ctl.isActive ? ctl.cameraShown : s.cameraBubble
        let devices = InputDevices.cameras()
        let chosen = s.cameraDeviceId.flatMap { id in devices.first { $0.uniqueID == id } } ?? devices.first
        var items = devices.map { d in
            Item(title: d.localizedName, checked: on && chosen?.uniqueID == d.uniqueID, action: { ctl.chooseCamera(d.uniqueID) })
        }
        if items.isEmpty { items.append(Item(title: "No camera found", enabled: false)) }
        items.append(Item(title: "", separator: true))
        items.append(Item(title: "Off", checked: !on, action: { ctl.cameraOff() }))
        return items
    }
}

struct HUDView: View {
    @ObservedObject var ctl: RecorderController
    @ObservedObject private var store = SettingsStore.shared   // shortcuts and devices in the labels
    @ObservedObject private var disk = DiskWatch.shared
    @ObservedObject private var live = LiveExport.shared
    @ObservedObject private var captions = LiveCaptions.shared
    var onShrink: () -> Void = {}
    @State private var levels = [Float](repeating: 0, count: 26)

    static let timerFont = NSFont.monospacedDigitSystemFont(ofSize: 18, weight: .medium)
    /// Fixed width for the timer, so the HUD doesn't shift every second.
    static let timerWidth: CGFloat = ceil(NSAttributedString(string: "0:00:00", attributes: [.font: timerFont]).size().width) + 2

    private var capturing: Bool { ctl.state == .recording || ctl.state == .paused }
    private var stripShown: Bool { HUDPanel.wantsStrip(on: store.s.liveCaptions, open: captions.expanded, state: ctl.state) }

    var body: some View {
        VStack(spacing: 0) {
            controls
            if stripShown {
                VStack(spacing: 0) {
                    Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.horizontal, 14)
                    CaptionStrip(captions: captions, paused: ctl.state == .paused)
                        .frame(width: HUDPanel.size.width, height: HUDPanel.stripHeight - 1)
                }
                .transition(.opacity)
            }
        }
        .animation(Motion.change(), value: stripShown)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(WindowDragArea())
        .glassPanel(radius: 20)
        .environment(\.colorScheme, .dark)
        // The main queue, not RunLoop.main: a run-loop scheduler pauses while a menu is open (the mic and camera menus).
        .onReceive(ctl.$micLevel.throttle(for: .milliseconds(70), scheduler: DispatchQueue.main, latest: true)) { v in
            levels.removeFirst(); levels.append(ctl.state == .recording && !ctl.micIsOff ? v : 0)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) { content }
            HStack(spacing: 10) {
                ForEach(metaItems) { item in
                    HStack(spacing: 4) {
                        Image(systemName: item.symbol).font(.system(size: 9, weight: .semibold))
                        if let t = item.text { Text(t).lineLimit(1).truncationMode(.tail) }
                    }
                    .foregroundStyle(item.color)
                    .layoutPriority(item.priority)
                    .help(item.help).accessibilityElement(children: .combine).accessibilityLabel(item.help)
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
                }
                if LiveCaptions.available, store.s.liveCaptions, capturing {
                    Spacer(minLength: 0)
                    stripChevron
                }
            }
            .font(.system(size: 10.5))
            .frame(height: 13)
            .padding(.leading, 2)
            .animation(Motion.change(), value: metaItems.map(\.id))
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 7)
        .frame(width: HUDPanel.size.width, height: HUDPanel.size.height, alignment: .leading)
    }

    /// Opens or closes the caption strip.
    private var stripChevron: some View {
        let open = captions.expanded
        let help = open ? "Hide the captions" : "Show the captions"
        return Button { captions.toggleExpanded() } label: {
            HStack(spacing: 3) {
                Text("Captions")
                Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(.white.opacity(0.6))
            .padding(.horizontal, 6).frame(height: 13).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    /// Low: the time left, in amber. Very low: a countdown, in red.
    private var diskWarning: (String, Color)? {
        guard ctl.state == .recording || ctl.state == .paused, let r = disk.reading else { return nil }
        switch r.level {
        case .ok: return nil
        case .low:
            // Under 5 GB but no rate yet (the first seconds, or right after a pause): say what's free instead.
            guard let left = r.secondsLeft else {
                return ("Space: \(ByteCountFormatter.string(fromByteCount: r.freeBytes, countStyle: .file)) free", .orange)
            }
            return ("Space: ~\(max(1, Int((left / 60).rounded()))) min", .orange)
        case .veryLow, .full:
            let s = Int(r.secondsLeft ?? 0)
            return ("Space: \(s / 60):\(String(format: "%02d", s % 60)) left", .red)
        }
    }

    struct MetaItem: Identifiable {
        var id: String
        var symbol: String
        var text: String?      // nil: the icon alone, its meaning in `help`
        var color: Color
        var help: String
        var priority: Double = 0   // kept whole first when the line runs out of room
    }

    /// The line under the controls: only what the buttons don't show. The mic and camera are the buttons' icons (their
    /// names are in the tooltips), so device names, which can be long, no longer push the rest off the end.
    private var metaItems: [MetaItem] {
        var items: [MetaItem] = []
        let dim = Color.white.opacity(0.5)
        if let (text, color) = diskWarning {
            items.append(MetaItem(id: "disk", symbol: "internaldrive", text: text, color: color, help: text, priority: 3))
        }
        if store.s.recordSystemAudio {
            items.append(MetaItem(id: "sys", symbol: "speaker.wave.2.fill", color: dim, help: "Recording system audio", priority: 2))
        }
        if let w = ctl.micWarning, ctl.state == .recording, !ctl.micIsOff {
            items.append(MetaItem(id: "mic", symbol: "exclamationmark.triangle.fill", text: w, color: .orange.opacity(0.9), help: w, priority: 1))
        }
        if let l = live.statusText {
            let waiting = if case .waiting = live.status { true } else { false }
            items.append(MetaItem(id: "live", symbol: waiting ? "hourglass" : "bolt.fill", text: l, color: dim, help: l))
        }
        return items
    }

    @ViewBuilder private var content: some View {
        switch ctl.state {
        case .countdown(let n):
            Text("\(n)").font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white).frame(width: 24)
                .contentTransition(.numericText(countsDown: true))
                .animation(Motion.change(), value: n)
            Text("Starting…").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.7))
            Spacer(minLength: 0)
            deviceButtons
            iconButton("xmark", "Cancel (\(store.s.recordShortcut.display))") { ctl.cancelCountdown() }
        case .finishing:
            ProgressView().controlSize(.small)
            Text("Saving the recording…").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.8))
            Spacer(minLength: 0)
        default:
            let paused = ctl.state == .paused
            // Paused is a state of its own: the light greys, the time and the waveform dim, the button turns to play.
            RecordLight(paused: paused)
                .animation(Motion.change(), value: paused)
            // The time changes without a roll: a numericText transition every second redraws the glass behind it
            // and cost several percent of CPU for the whole recording.
            Text(ctl.elapsedText).font(Font(Self.timerFont)).foregroundStyle(.white.opacity(paused ? 0.55 : 1))
                .animation(Motion.change(), value: paused)
                .frame(width: Self.timerWidth, alignment: .leading)
                .padding(.leading, 4)
            Waveform(levels: levels)
                .frame(maxWidth: .infinity)
                .opacity(paused ? 0.35 : 1)
                .animation(Motion.change(), value: paused)
            Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 20).padding(.horizontal, 2)
            deviceButtons
            iconButton(paused ? "play.fill" : "pause.fill", "\(paused ? "Resume" : "Pause") (\(store.s.pauseShortcut.display))") { ctl.togglePause() }
            Button { Task { await ctl.stop() } } label: {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).frame(width: 9, height: 9)
                    Text("Stop").font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 11).frame(height: 32)
            }
            .buttonStyle(RaisedButtonStyle(prominent: true))
            .help("Stop (\(store.s.recordShortcut.display))")
            Button(action: onShrink) {
                Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6)).frame(width: 26, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Shrink to a dot (drag it anywhere)").accessibilityLabel("Shrink to a dot")
        }
    }

    @ViewBuilder private var deviceButtons: some View {
        let s = store.s
        let micOff = ctl.micIsOff
        menuButton(micOff ? "mic.slash" : "mic", "Microphone: \(micOff ? "off" : InputDevices.micName(s))", dim: micOff) {
            PopupMenu.show(PopupMenu.microphone(ctl), title: "Microphone")
        }
        if LiveCaptions.available {
            let on = s.liveCaptions
            Button { captions.setOn(!on) } label: {
                Image(systemName: on ? "captions.bubble.fill" : "captions.bubble").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(on ? 0.95 : 0.45)).frame(width: 32, height: 32)
            }
            .buttonStyle(RaisedButtonStyle())
            .help(on ? "Live captions: on (they're never in the recording)" : "Live captions: off")
            .accessibilityLabel("Live captions").accessibilityValue(on ? "On" : "Off")
        }
        menuButton(ctl.cameraShown ? "video" : "video.slash", "Camera: \(ctl.cameraShown ? InputDevices.cameraName(s) : "off")", dim: !ctl.cameraShown) {
            PopupMenu.show(PopupMenu.camera(ctl), title: "Camera")
        }
    }

    private func menuButton(_ symbol: String, _ help: String, dim: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                Image(systemName: "chevron.up").font(.system(size: 7, weight: .bold)).opacity(0.7)
            }
            .foregroundStyle(.white.opacity(dim ? 0.45 : 0.95))
            .padding(.horizontal, 8).frame(height: 32)
        }
        .buttonStyle(RaisedButtonStyle())
        .help(help).accessibilityLabel(help)
    }

    private func iconButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).frame(width: 32, height: 32)
                .contentTransition(Motion.reduced ? .identity : .symbolEffect(.replace))
                .animation(Motion.change(Motion.fast), value: symbol)
        }
        .buttonStyle(RaisedButtonStyle())
        .help(help).accessibilityLabel(help)
    }
}

/// The last two lines the live captions heard, the one being spoken updating as it goes. The HUD's panel is never
/// in a recording (`sharingType = .none`), so neither are these.
struct CaptionStrip: View {
    @ObservedObject var captions: LiveCaptions
    var paused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let status = captions.statusText, captions.lines.isEmpty || isProblem {
                Text(status).foregroundStyle(.white.opacity(0.5)).lineLimit(1).truncationMode(.tail)
            } else {
                ForEach(captions.lines) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let who = line.speaker {
                            Text(who.label).font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(who == .you ? Theme.emberText : Color(red: 0.55, green: 0.8, blue: 1))
                                .frame(width: 42, alignment: .leading)
                        }
                        // The newest words matter most: a long line loses its start, not its end.
                        Text(line.text).lineLimit(1).truncationMode(.head)
                            .foregroundStyle(.white.opacity(line.settled ? 0.62 : 0.95))
                            .animation(Motion.change(), value: line.settled)
                    }
                    // A new line rises in under the last; the oldest rises away.
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)),
                                            removal: .opacity.combined(with: .offset(y: -8))))
                }
            }
        }
        .animation(Motion.enter(), value: captions.lines.map(\.id))
        .font(.system(size: 13, weight: .medium))
        .opacity(paused ? 0.6 : 1)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Captions")
    }

    private var isProblem: Bool { if case .failed = captions.model { return true }; return false }
}

/// The mic's recent levels as lit bars, fading out at both ends.
struct Waveform: View {
    var levels: [Float]
    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(levels.indices, id: \.self) { i in
                let v = CGFloat(min(1, max(0, levels[i])))
                Capsule()
                    .fill(LinearGradient(colors: [Theme.ember, Theme.ember.opacity(0.5)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 2.5, height: max(3, v * 26))
                    .shadow(color: Theme.ember.opacity(Double(v) * 0.8), radius: 4)
            }
        }
        .frame(height: 28)
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.15),
                                     .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
        .animation(.linear(duration: 0.07), value: levels)
        .accessibilityHidden(true)
    }
}

// MARK: Camera bubble (a normal on-screen window, so display/region captures include it)

@MainActor
final class CameraBubble {
    private var panel: NSPanel?
    private var session: AVCaptureSession?

    var isShown: Bool { panel != nil }

    nonisolated static func cameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                         mediaType: .video, position: .unspecified).devices
    }

    /// Bumped by every show and hide: a show that was waiting on camera access gives up if anything came after it
    /// (camera off, Stop, another camera picked), so no bubble or camera is left on.
    private var generation = 0

    /// Shows the bubble with `deviceID` (nil or unplugged: the default camera); if it's already up, switches camera
    /// in place, keeping where it was left.
    func show(deviceID: String? = nil) async {
        let keep = panel?.frame.origin
        hide()
        let gen = generation
        guard await AVCaptureDevice.requestAccess(for: .video), gen == generation,
              let dev = deviceID.flatMap({ AVCaptureDevice(uniqueID: $0) }) ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: dev) else { return }
        let s = AVCaptureSession(); s.sessionPreset = .high
        if s.canAddInput(input) { s.addInput(input) }
        session = s
        let size: CGFloat = 220
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .floating; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        v.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: s)
        layer.frame = v.bounds; layer.videoGravity = .resizeAspectFill
        layer.cornerRadius = size / 2; layer.masksToBounds = true
        layer.borderWidth = 3; layer.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        layer.connection?.automaticallyAdjustsVideoMirroring = false
        layer.connection?.isVideoMirrored = true
        v.layer?.addSublayer(layer)
        p.contentView = v
        if let keep { p.setFrameOrigin(keep) }
        else if let sc = NSScreen.main { p.setFrameOrigin(NSPoint(x: sc.visibleFrame.minX + 40, y: sc.visibleFrame.minY + 40)) }
        p.orderFrontRegardless()
        panel = p
        DispatchQueue.global().async { s.startRunning() }
    }

    func hide() {
        generation += 1
        if let s = session { DispatchQueue.global().async { s.stopRunning() } }
        session = nil; panel?.orderOut(nil); panel = nil
    }
}
