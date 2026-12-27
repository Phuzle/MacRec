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

@MainActor
final class HUDPanel {
    private var panel: NSPanel?
    func show(_ ctl: RecorderController) {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 64), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.sharingType = .none; p.isMovableByWindowBackground = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: HUDView(ctl: ctl))
            if let s = NSScreen.main {
                p.setFrameOrigin(NSPoint(x: s.frame.midX - 130, y: s.frame.maxY - 110))
            }
            panel = p
        }
        panel?.orderFrontRegardless()
    }
    func hide() { panel?.orderOut(nil); panel = nil }
}

struct MicMeter: View {
    var level: Float, warn: String?
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: warn == nil ? "mic.fill" : "mic.slash.fill").font(.caption)
                .foregroundStyle(warn == nil ? Color.secondary : Color.orange)
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(level > 0.9 ? Color.red : Color.green).frame(width: 34 * CGFloat(min(1, level)))
            }.frame(width: 34, height: 5)
        }.help(warn ?? "Mic level")
    }
}

struct HUDView: View {
    @ObservedObject var ctl: RecorderController
    /// Fixed width for the timer, so the HUD doesn't shift every second: the width of "00:00:00" in the timer's font.
    static let timerWidth: CGFloat = {
        let size = NSFont.preferredFont(forTextStyle: .title3).pointSize
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)
        return ceil(NSAttributedString(string: "00:00:00", attributes: [.font: font]).size().width) + 1
    }()
    var body: some View {
        HStack(spacing: 12) {
            switch ctl.state {
            case .countdown(let n):
                Text("\(n)").font(.system(size: 34, weight: .bold, design: .rounded)).frame(width: 44)
                Text("Starting…").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { ctl.cancelCountdown() }.buttonStyle(.bordered)
            default:
                Circle().fill(ctl.state == .paused ? Color.orange : Color.red).frame(width: 10, height: 10)
                    .opacity(ctl.state == .paused ? 1 : 0.9)
                Text(ctl.elapsedText).font(.system(.title3).monospacedDigit().weight(.medium))
                    .frame(width: Self.timerWidth, alignment: .leading)
                if ctl.state == .recording, ctl.recordsMic {
                    MicMeter(level: ctl.micLevel, warn: ctl.micWarning)
                }
                Spacer()
                Button { ctl.togglePause() } label: { Image(systemName: ctl.state == .paused ? "play.fill" : "pause.fill") }
                    .buttonStyle(.bordered).help("Pause / Resume (⌘⇧P)")
                Button { Task { await ctl.stop() } } label: { Image(systemName: "stop.fill") }
                    .buttonStyle(.borderedProminent).tint(.red).help("Stop (⌘⇧R)")
            }
        }
        .padding(.horizontal, 16).frame(width: 260, height: 64)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.12)))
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
