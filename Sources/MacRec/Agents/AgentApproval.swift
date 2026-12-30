import AppKit
import SwiftUI

/// The overlay that asks the person at the Mac to allow an agent's recording or upload.
///
/// Some agents drive the mouse and keyboard themselves, or read and press controls through accessibility, so the
/// overlay must only take answers from a person:
/// - every control acts only on clicks that come from the hardware (an event's source process is 0; clicks that
///   software posts carry the poster's process id) and is no accessibility element, so `AXPress` can't reach it;
/// - the windows are left out of screen capture (`sharingType = .none`), so an agent working from screenshots doesn't
///   see them;
/// - the buttons only work after a moment, so a click already on its way doesn't land on Allow.
@MainActor
final class AgentApproval {
    static let shared = AgentApproval()
    static let timeout = 60
    static let armDelay: TimeInterval = 1.0

    struct Sources: Equatable, Sendable { var mic: Bool; var systemAudio: Bool; var camera: Bool }

    struct Who: Equatable {
        var title: String
        var detail: String
        var signed: Bool
        var client: String?
        init(title: String, detail: String, signed: Bool, client: String?) { self.title = title; self.detail = detail; self.signed = signed; self.client = client }
        @MainActor init(_ s: AgentSession) {
            self.init(title: s.title, detail: s.identity?.detail ?? "MacRec couldn't check which program this is",
                      signed: s.identity?.isSigned ?? false, client: s.client.name.map { c in [c, s.client.version].compactMap { $0 }.joined(separator: " ") })
        }
    }

    struct RecordAsk: Equatable {
        var session: UUID
        var who: Who
        var reason: String
        var target: String
        var icon: String
        var outline: CGRect        // global, top-left origin
        var sources: Sources
        var maxMinutes: Int
    }

    struct UploadAsk: Equatable {
        var session: UUID
        var who: Who
        var title: String
        var detail: String
        var destinations: [String]
    }

    enum Ask: Equatable {
        case record(RecordAsk), upload(UploadAsk)
        var session: UUID { switch self { case .record(let r): return r.session; case .upload(let u): return u.session } }
    }

    enum Answer: Equatable { case denied, timedOut, cancelled, allowed(Sources, untilDisconnect: Bool) }

    private var panel: NSPanel?
    private var outline: NSWindow?
    private var model: ApprovalModel?
    private var continuation: CheckedContinuation<Answer, Never>?
    private var session: UUID?
    private var ticker: Task<Void, Never>?

    var isOpen: Bool { continuation != nil }

    func ask(_ a: Ask) async -> Answer {
        guard continuation == nil else { return .cancelled }
        return await withCheckedContinuation { c in
            continuation = c
            session = a.session
            show(a)
        }
    }

    /// The agent disconnected while asking.
    func cancel(session id: UUID) { if session == id { finish(.cancelled) } }

    private func finish(_ a: Answer) {
        ticker?.cancel(); ticker = nil
        panel?.orderOut(nil); panel = nil
        outline?.orderOut(nil); outline = nil
        model = nil
        let c = continuation
        continuation = nil; session = nil
        c?.resume(returning: a)
    }

    // MARK: Windows

    private func show(_ a: Ask) {
        let m = ApprovalModel(ask: a) { [weak self] answer in self?.finish(answer) }
        model = m
        var screenRect: CGRect?
        if case .record(let r) = a {
            screenRect = Self.appKitRect(r.outline)
            outline = Self.outlineWindow(screenRect!)
        }
        let screen = screenRect.flatMap { r in NSScreen.screens.first { $0.frame.intersects(r) && $0.frame.contains(CGPoint(x: r.midX, y: r.midY)) } }
            ?? NSScreen.main ?? NSScreen.screens.first
        let host = NSHostingView(rootView: ApprovalView(model: m))
        let size = host.fittingSize
        let p = ApprovalPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.sharingType = Self.previewVisible ? .readOnly : .none
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.appearance = NSAppearance(named: .darkAqua)
        p.contentView = host
        if let f = screen?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.minY + f.height * 0.62 - size.height / 2))
        }
        p.orderFrontRegardless()
        panel = p
        NSSound(named: "Tink")?.play()
        ticker = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.armDelay))
            m.armed = true
            while m.secondsLeft > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                m.secondsLeft -= 1
            }
            self?.finish(.timedOut)
        }
    }

    /// ScreenCaptureKit's global rect (top-left origin of the main display) → AppKit's (bottom-left).
    static func appKitRect(_ r: CGRect) -> CGRect {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    private static func outlineWindow(_ r: CGRect) -> NSWindow {
        let w = NSWindow(contentRect: r.insetBy(dx: -4, dy: -4), styleMask: .borderless, backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
        w.ignoresMouseEvents = true
        w.sharingType = Self.previewVisible ? .readOnly : .none
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.contentView = OutlineView()
        w.orderFrontRegardless()
        return w
    }

    /// Development only (`--approval-preview visible`): screenshots can see the overlay, to check its layout.
    #if DEBUG
    static var previewVisible = false
    #else
    static let previewVisible = false
    #endif

    #if DEBUG
    /// `MacRec --approval-preview [visible] [upload]`: shows the overlay with made-up requests and prints the answer.
    static func preview(visible: Bool, upload: Bool) async {
        previewVisible = visible
        let who = Who(title: "claude", detail: "signed by Anthropic PBC · in Terminal", signed: true, client: "claude-code 2.1.0")
        let main = NSScreen.screens.first?.frame ?? .zero
        let ask: Ask = upload
            ? .upload(.init(session: UUID(), who: who, title: "Demo: onboarding flow", detail: "01:42 · 38 MB", destinations: ["Google Drive"]))
            : .record(.init(session: UUID(), who: who, reason: "Record a short demo of the new onboarding screens for the pull request.",
                            target: "One window: Safari “MacRec — Welcome”", icon: "macwindow",
                            outline: CGRect(x: main.width * 0.2, y: main.height * 0.2, width: main.width * 0.6, height: main.height * 0.6),
                            sources: .init(mic: false, systemAudio: true, camera: false), maxMinutes: 10))
        print("answer:", await shared.ask(ask))
    }
    #endif

    #if DEBUG
    /// `MacRec --approval-render <out.png> [upload]`: draws the overlay into a picture, to check the layout.
    static func render(to path: String, upload: Bool) {
        let who = Who(title: "claude", detail: "signed by Anthropic PBC · in Terminal", signed: true, client: "claude-code 2.1.0")
        let ask: Ask = upload
            ? .upload(.init(session: UUID(), who: who, title: "Demo: onboarding flow", detail: "01:42 · 38 MB", destinations: ["Google Drive"]))
            : .record(.init(session: UUID(), who: who, reason: "Record a short demo of the new onboarding screens for the pull request.",
                            target: "One window: Safari “MacRec — Welcome”", icon: "macwindow", outline: .zero,
                            sources: .init(mic: false, systemAudio: true, camera: false), maxMinutes: 10))
        let m = ApprovalModel(ask: ask) { _ in }
        m.armed = true; m.secondsLeft = 52
        let r = ImageRenderer(content: ApprovalView(model: m, picture: true).padding(30).background(Color(white: 0.16)))
        r.scale = 2
        guard let cg = r.cgImage, let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { print("render failed"); return }
        try? data.write(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }
    #endif

    // MARK: Telling a person from software

    /// A click or key press counts only when it came from the hardware.
    static func isHuman(_ e: NSEvent) -> Bool {
        guard let cg = e.cgEvent else { return false }
        return isHuman(sourcePID: cg.getIntegerValueField(.eventSourceUnixProcessID))
    }

    /// Hardware events have no source process; events that software posts carry its process id.
    nonisolated static func isHuman(sourcePID: Int64) -> Bool { sourcePID == 0 }
}

private final class ApprovalPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The dashed frame around what will be recorded.
private final class OutlineView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 6, yRadius: 6)
        path.lineWidth = 3
        path.setLineDash([10, 6], count: 2, phase: 0)
        Theme.nsEmber.setStroke()
        path.stroke()
    }
}

@MainActor
final class ApprovalModel: ObservableObject {
    let ask: AgentApproval.Ask
    @Published var sources: AgentApproval.Sources
    @Published var armed = false
    @Published var secondsLeft = AgentApproval.timeout
    /// The last click came from software and was ignored.
    @Published var ignored = false
    private let answer: (AgentApproval.Answer) -> Void

    init(ask: AgentApproval.Ask, answer: @escaping (AgentApproval.Answer) -> Void) {
        self.ask = ask; self.answer = answer
        if case .record(let r) = ask { sources = r.sources } else { sources = .init(mic: false, systemAudio: false, camera: false) }
    }

    func deny() { answer(.denied) }
    func allow(untilDisconnect: Bool) { guard armed else { return }; answer(.allowed(sources, untilDisconnect: untilDisconnect)) }
}

/// Runs `action` on a click by a person: the press and the release both from the hardware, the release inside.
/// Not an accessibility element, so accessibility clients can't press it.
private struct Glass: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View {
        if on { content.glassPanel(radius: 18) } else { content }
    }
}

private struct HumanClick: NSViewRepresentable {
    var action: () -> Void
    var ignored: () -> Void

    func makeNSView(context: Context) -> HumanClickView { HumanClickView() }
    func updateNSView(_ v: HumanClickView, context: Context) { v.action = action; v.ignored = ignored }

    final class HumanClickView: NSView {
        var action: () -> Void = {}
        var ignored: () -> Void = {}
        private var down = false
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func isAccessibilityElement() -> Bool { false }
        override func accessibilityPerformPress() -> Bool { false }
        override func mouseDown(with e: NSEvent) {
            down = AgentApproval.isHuman(e)
            if !down { ignored() }
        }
        override func mouseUp(with e: NSEvent) {
            defer { down = false }
            guard down, AgentApproval.isHuman(e), bounds.contains(convert(e.locationInWindow, from: nil)) else { return }
            action()
        }
    }
}

struct ApprovalView: View {
    @ObservedObject var model: ApprovalModel
    /// Drawn into a picture (`--approval-render`): AppKit views (the glass, the click catchers) can't be, so they're left out.
    var picture = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.ask {
            case .record(let r): record(r)
            case .upload(let u): upload(u)
            }
            buttons
            footer
        }
        .padding(18)
        .frame(width: 460, alignment: .leading)
        .background { if picture { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(white: 0.12)) } }
        .modifier(Glass(on: !picture))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        switch model.ask {
        case .record(let r): return "\(r.who.title) wants to record: \(r.target). Answer with the mouse."
        case .upload(let u): return "\(u.who.title) wants to upload \(u.title). Answer with the mouse."
        }
    }

    private func header(_ icon: String, _ color: Color, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 20, weight: .semibold)).foregroundStyle(color)
            Text(text).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func whoRow(_ w: AgentApproval.Who) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: w.signed ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(w.signed ? Color.green : Color.orange).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(w.detail).font(.system(size: 12.5))
                if let c = w.client { Text("Calls itself “\(c)”").font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText) }
            }
        }
    }

    private func row(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(Theme.secondaryText).frame(width: 18)
            Text(text).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func record(_ r: AgentApproval.RecordAsk) -> some View {
        header("record.circle.fill", Theme.ember, "\(r.who.title) wants to record your screen")
        whoRow(r.who)
        row(r.icon, r.target + " (outlined on screen)")
        HStack(spacing: 8) {
            chip("mic.fill", "mic.slash", "Microphone", \.mic)
            chip("speaker.wave.2.fill", "speaker.slash", "System audio", \.systemAudio)
            chip("video.fill", "video.slash", "Camera", \.camera)
        }
        .padding(.leading, 28)
        row("timer", "Stops by itself after \(r.maxMinutes) min of recording, or when the agent disconnects. You can stop it any time from the controls.")
        reason(r.reason)
    }

    @ViewBuilder private func upload(_ u: AgentApproval.UploadAsk) -> some View {
        header("icloud.and.arrow.up.fill", Theme.emberText, "\(u.who.title) wants to upload a recording")
        whoRow(u.who)
        row("film", "“\(u.title)” · \(u.detail)")
        row("arrow.up.right.square", "To " + u.destinations.joined(separator: " and ") + ", with a share link the agent gets back")
    }

    private func reason(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("“\(text)”").font(.system(size: 12.5)).italic().fixedSize(horizontal: false, vertical: true)
            Text("Its reason, in its own words").font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.06)))
    }

    private func chip(_ icon: String, _ offIcon: String, _ label: String, _ key: WritableKeyPath<AgentApproval.Sources, Bool>) -> some View {
        let on = model.sources[keyPath: key]
        return HStack(spacing: 5) {
            Image(systemName: on ? icon : offIcon).font(.system(size: 10.5, weight: .semibold))
            Text(label).font(.system(size: 11.5, weight: .medium))
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .foregroundStyle(on ? Theme.emberText : Theme.secondaryText)
        .background(Capsule().fill(on ? Theme.ember.opacity(0.18) : Color.white.opacity(0.06)))
        .overlay(Capsule().strokeBorder(on ? Theme.ember.opacity(0.45) : Theme.edge))
        .overlay { if !picture { HumanClick(action: { model.sources[keyPath: key].toggle() }, ignored: { model.ignored = true }) } }
        .help(on ? "\(label) will be recorded. Click to leave it out." : "\(label) won't be recorded. Click to include it.")
    }

    private func button(_ title: String, primary: Bool = false, enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        Text(title)
            .font(.system(size: 12.5, weight: primary ? .semibold : .medium))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(primary ? Theme.emberInk : Color.white)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(primary ? Theme.ember : Color.white.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(primary ? Color.clear : Theme.edge))
            .opacity(enabled ? 1 : 0.4)
            .overlay { if !picture { HumanClick(action: { if enabled { action() } }, ignored: { model.ignored = true }) } }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            button("Deny") { model.deny() }
            Spacer(minLength: 8)
            if case .record = model.ask {
                button("Allow until it disconnects", enabled: model.armed) { model.allow(untilDisconnect: true) }
                button("Allow once", primary: true, enabled: model.armed) { model.allow(untilDisconnect: false) }
            } else {
                button("Allow", primary: true, enabled: model.armed) { model.allow(untilDisconnect: false) }
            }
        }
        .padding(.top, 2)
    }

    private var footer: some View {
        Group {
            if model.ignored {
                Text("A click from software was ignored. Only a click with your own mouse or trackpad counts here.")
                    .foregroundStyle(.orange)
            } else {
                Text("Denied by itself in \(model.secondsLeft) s. Only a real click counts; agents can't see or press this.")
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .font(.system(size: 10.5))
        .fixedSize(horizontal: false, vertical: true)
    }
}
