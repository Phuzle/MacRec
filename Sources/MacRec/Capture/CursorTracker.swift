import AppKit

/// Records cursor position + clicks (absolute host-clock time, CG global top-left coordinates) into a sidecar JSON.
/// Auto-zoom maps these onto the video timeline afterwards.
@MainActor
final class CursorTracker {
    struct Event: Codable { var t: Double; var x: Double; var y: Double; var kind: String }
    struct Doc: Codable {
        var version = 2
        var captureRect: [Double]       // x, y, w, h in global points (top-left origin)
        var firstFrameHost: Double
        var pauses: [[Double]]
        var events: [Event]
        var windowRects: [RectSample]? = nil   // present for window capture: where the window was over time
    }
    struct RectSample: Codable { var t: Double; var x: Double; var y: Double; var w: Double; var h: Double }
    private var events: [Event] = []
    private var timer: Timer?
    private var monitors: [Any] = []
    private var running = false
    private var windowID: CGWindowID?
    private var rects: [RectSample] = []
    private var tick = 0

    private func sampleWindow() {
        guard let id = windowID,
              let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let b = list.first?[kCGWindowBounds as String] as? [String: Any],
              let r = CGRect(dictionaryRepresentation: b as CFDictionary), r.width > 1, r.height > 1 else { return }
        if let l = rects.last, l.x == r.minX, l.y == r.minY, l.w == r.width, l.h == r.height { return }
        rects.append(RectSample(t: RecordingEngine.hostNow().seconds, x: r.minX, y: r.minY, w: r.width, h: r.height))
    }

    private static func cgPoint() -> CGPoint {
        let p = NSEvent.mouseLocation
        let h = NSScreen.screens.first?.frame.height ?? 0   // primary screen defines the global flip
        return CGPoint(x: p.x, y: h - p.y)
    }

    func start(windowID: CGWindowID? = nil) {
        events = []; rects = []; tick = 0; self.windowID = windowID; running = true
        sampleWindow()
        // Common modes: keeps sampling while a menu is open (a default-mode timer pauses then, leaving a gap).
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample("move") }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        for mask: NSEvent.EventTypeMask in [.leftMouseDown, .rightMouseDown] {
            if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
                Task { @MainActor in self?.sample("down") }
            }) { monitors.append(m) }
        }
    }

    private func sample(_ kind: String) {
        guard running else { return }
        if kind == "move" { tick += 1; if tick % 4 == 0 { sampleWindow() } } else { sampleWindow() }
        let p = Self.cgPoint()
        events.append(Event(t: RecordingEngine.hostNow().seconds, x: p.x, y: p.y, kind: kind))
    }

    func stop(writeTo url: URL, captureRect: CGRect, firstFrameHost: Double, pauses: [[Double]]) {
        running = false
        timer?.invalidate(); timer = nil
        monitors.forEach { NSEvent.removeMonitor($0) }; monitors = []
        let doc = Doc(captureRect: [captureRect.minX, captureRect.minY, captureRect.width, captureRect.height],
                      firstFrameHost: firstFrameHost, pauses: pauses, events: events,
                      windowRects: windowID == nil ? nil : rects)
        if let d = try? JSONEncoder().encode(doc) { try? d.write(to: url) }
    }
}
