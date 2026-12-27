import AppKit
import SwiftUI
import AVFoundation

// MARK: Region selection

final class RegionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

final class RegionView: NSView {
    var onDone: ((CGRect?) -> Void)?
    private var start: NSPoint?
    private var current: NSRect = .zero

    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with e: NSEvent) { start = convert(e.locationInWindow, from: nil); current = .zero; needsDisplay = true }
    override func mouseDragged(with e: NSEvent) {
        guard let s = start else { return }
        let p = convert(e.locationInWindow, from: nil)
        current = NSRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) { onDone?(current.width > 40 && current.height > 40 ? current : nil) }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { onDone?(nil) } }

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
        NSColor.systemRed.setStroke()
        let path = NSBezierPath(rect: current); path.lineWidth = 2; path.stroke()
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
                win.orderOut(nil)
                if let r { cont.resume(returning: (screen, CGRect(x: r.minX, y: screen.frame.height - r.maxY, width: r.width, height: r.height))) }
                else { cont.resume(returning: nil) }
            }
            win.contentView = v
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil); win.makeFirstResponder(v)
        }
    }
}

// MARK: HUD (hidden from recordings via sharingType = .none)

/// The floating recording controls: a 220×44 capsule you can drag anywhere outside the menu bar.
/// It remembers where it was left, per Mac (and per `MACREC_PROFILE`).
@MainActor
final class HUDPanel: NSObject, NSWindowDelegate {
    static let size = NSSize(width: 220, height: 44)
    private static let originKey = "macrec.hudOrigin"
    private var panel: NSPanel?
    private var saveWork: DispatchWorkItem?

    func show(_ ctl: RecorderController) {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.sharingType = .none
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: HUDView(ctl: ctl))
            p.setFrameOrigin(Self.restoredOrigin())
            p.delegate = self
            panel = p
        }
        panel?.orderFrontRegardless()
    }

    func hide() {
        saveWork?.cancel(); saveWork = nil
        panel?.orderOut(nil); panel?.delegate = nil; panel = nil
    }

    // Moves arrive many times during a drag; settle (keep clear of the menu bar, save) once it stops.
    nonisolated func windowDidMove(_ notification: Notification) {
        MainActor.assumeIsolated {
            saveWork?.cancel()
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.settle() } }
            saveWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
        }
    }

    private func settle() {
        guard let p = panel else { return }
        let o = Self.clamped(p.frame)
        if o != p.frame.origin { p.setFrameOrigin(o) }
        Profile.defaults.set(NSStringFromPoint(o), forKey: Self.originKey)
    }

    private static func restoredOrigin() -> NSPoint {
        if let s = Profile.defaults.string(forKey: originKey) {
            return clamped(NSRect(origin: NSPointFromString(s), size: size))
        }
        // First time: top centre of the screen with the menu bar, just below it.
        let v = (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: v.midX - size.width / 2, y: v.maxY - size.height - 12)
    }

    /// Keeps the whole capsule on one screen and out of the menu bar and Dock (`visibleFrame` leaves both out).
    private static func clamped(_ r: NSRect) -> NSPoint {
        let screens = NSScreen.screens
        let overlap = { (s: NSScreen) -> CGFloat in let i = s.frame.intersection(r); return i.isNull ? 0 : i.width * i.height }
        guard let screen = screens.max(by: { overlap($0) < overlap($1) }).flatMap({ overlap($0) > 0 ? $0 : nil }) ?? screens.first else {
            return r.origin
        }
        let v = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        return NSPoint(x: min(max(r.minX, v.minX), v.maxX - r.width),
                       y: min(max(r.minY, v.minY), v.maxY - r.height))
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

struct MicMeter: View {
    var level: Float, warn: String?, on: Bool
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: !on ? "mic.slash.fill" : warn == nil ? "mic.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold)).frame(width: 12)
                .foregroundStyle(on && warn != nil ? Color.orange : Color.white.opacity(0.8))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(level > 0.9 ? Color.red : Color.green).frame(width: 20 * CGFloat(min(1, max(0, level))))
            }.frame(width: 20, height: 4)
        }
        .opacity(on ? 1 : 0.35)
        .help(!on ? "Microphone off" : warn ?? "Mic level")
    }
}

struct HUDView: View {
    @ObservedObject var ctl: RecorderController
    @ObservedObject private var store = SettingsStore.shared   // the shortcuts in the tooltips
    /// The title3 size (15 pt) with tabular digits.
    static let timerFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .title3).pointSize, weight: .medium)
    /// Fixed width for the timer, so the HUD doesn't shift every second: the width of "00:00:00" in the timer's font.
    static let timerWidth: CGFloat = ceil(NSAttributedString(string: "00:00:00", attributes: [.font: timerFont]).size().width) + 1

    var body: some View {
        HStack(spacing: 8) { content }
            .padding(.leading, 14).padding(.trailing, 8)
            .frame(width: HUDPanel.size.width, height: HUDPanel.size.height)
            .background(WindowDragArea())
            .background(Capsule().fill(.black.opacity(0.35)))
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.14)))
            .clipShape(Capsule())
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        switch ctl.state {
        case .countdown(let n):
            Text("\(n)").font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white).frame(width: 22)
            Text("Starting…").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.7))
            Spacer(minLength: 0)
            HUDButton(symbol: "xmark", help: "Cancel (\(store.s.recordShortcut.display))") { ctl.cancelCountdown() }
        default:
            let paused = ctl.state == .paused
            let mic = ctl.recordsMic
            Circle().fill(paused ? Color.orange : Color.red).frame(width: 8, height: 8)
            Text(ctl.elapsedText).font(Font(Self.timerFont)).foregroundStyle(.white)
                .frame(width: Self.timerWidth, alignment: .leading)
            MicMeter(level: mic && ctl.state == .recording ? ctl.micLevel : 0, warn: ctl.micWarning, on: mic)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                HUDButton(symbol: paused ? "play.fill" : "pause.fill", help: "\(paused ? "Resume" : "Pause") (\(store.s.pauseShortcut.display))") { ctl.togglePause() }
                HUDButton(symbol: "stop.fill", help: "Stop (\(store.s.recordShortcut.display))", tint: .red) { Task { await ctl.stop() } }
            }
            .disabled(ctl.state == .finishing)
        }
    }
}

private struct HUDButton: View {
    var symbol: String, help: String, tint: Color? = nil
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(tint ?? Color.white.opacity(0.16)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

// MARK: Camera bubble (a normal on-screen window, so display/region captures include it)

@MainActor
final class CameraBubble {
    private var panel: NSPanel?
    private var session: AVCaptureSession?

    func show() async {
        guard panel == nil else { return }
        guard await AVCaptureDevice.requestAccess(for: .video),
              let dev = AVCaptureDevice.default(for: .video),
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
        if let sc = NSScreen.main { p.setFrameOrigin(NSPoint(x: sc.visibleFrame.minX + 40, y: sc.visibleFrame.minY + 40)) }
        p.orderFrontRegardless()
        panel = p
        DispatchQueue.global().async { s.startRunning() }
    }

    func hide() {
        if let s = session { DispatchQueue.global().async { s.stopRunning() } }
        session = nil; panel?.orderOut(nil); panel = nil
    }
}
