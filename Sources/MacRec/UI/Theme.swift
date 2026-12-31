import AppKit
import QuartzCore
import AVFoundation
import SwiftUI

/// MacRec's look outside the browser: dark glass, one ember light (the record dot's colour).
enum Theme {
    static let ember = Color(red: 1.0, green: 0.357, blue: 0.180)          // #ff5b2e
    static let emberInk = Color(red: 0.086, green: 0.031, blue: 0.012)     // text on ember
    static let emberText = Color(red: 1.0, green: 0.541, blue: 0.4)        // ember as text on dark
    static let nsEmber = NSColor(srgbRed: 1.0, green: 0.357, blue: 0.180, alpha: 1)
    static let secondaryText = Color.white.opacity(0.62)
    static let edge = Color.white.opacity(0.10)
    static let shine = Color.white.opacity(0.12)
}

/// Motion outside the browser: the same durations and curves as the web UI's (`web/src/index.css`). Things that
/// come in ease out, things that go ease in, a change of state eases both ways. With Reduce motion on (System
/// Settings › Accessibility › Display), nothing moves: the animations are nil and changes happen at once.
enum Motion {
    static let exit = 0.12, fast = 0.15, base = 0.25, slow = 0.30

    /// Reduce motion, as the system has it now.
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Coming in: fast at first, settling (the web's `--ease-out`).
    static func enter(_ d: Double = base, reduced: Bool = reduced) -> Animation? {
        reduced ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: d)
    }
    /// Going: slow at first, then away (`--ease-in`).
    static func leave(_ d: Double = exit, reduced: Bool = reduced) -> Animation? {
        reduced ? nil : .timingCurve(0.55, 0, 1, 0.45, duration: d)
    }
    /// One state to another, in place (`--ease-in-out`).
    static func change(_ d: Double = base, reduced: Bool = reduced) -> Animation? {
        reduced ? nil : .timingCurve(0.65, 0, 0.35, 1, duration: d)
    }
    /// A small spring, for something that lands.
    static func snap(reduced: Bool = reduced) -> Animation? {
        reduced ? nil : .spring(duration: slow, bounce: 0.3)
    }

    /// The same curves for AppKit (windows, layers).
    static let enterCurve = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
    static let leaveCurve = CAMediaTimingFunction(controlPoints: 0.55, 0, 1, 0.45)

    /// Fades a window in (alpha 0 → 1) as it comes to the front; at once with Reduce motion.
    @MainActor static func fadeIn(_ w: NSWindow, _ d: Double = base) {
        guard !reduced else { w.alphaValue = 1; return }
        w.alphaValue = 0
        NSAnimationContext.runAnimationGroup { c in
            c.duration = d; c.timingFunction = enterCurve
            w.animator().alphaValue = 1
        }
    }

    /// Fades a window out, then orders it out.
    @MainActor static func fadeOut(_ w: NSWindow, _ d: Double = exit) {
        guard !reduced else { w.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = d; c.timingFunction = leaveCurve
            w.animator().alphaValue = 0
        }, completionHandler: { w.orderOut(nil); w.alphaValue = 1 })
    }
}

/// Frosted glass behind SwiftUI content (an NSVisualEffectView: it blurs what's behind the window).
struct GlassBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

extension View {
    /// A glass panel: blur, a dark tint, a hairline edge lit along the top.
    func glassPanel(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Color.black.opacity(0.28), in: shape)
            .background { GlassBackground().clipShape(shape) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.edge))
            .overlay(alignment: .top) {
                shape.strokeBorder(LinearGradient(colors: [Theme.shine, .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
            }
    }

    /// A pressed-in area (rows of settings, a meter).
    func well(radius: CGFloat) -> some View {
        background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.white.opacity(0.06)))
    }
}

/// A raised button: a faint gradient, a lit top edge. `prominent` is the ember one (Record, Stop).
struct RaisedButtonStyle: ButtonStyle {
    var prominent = false
    var radius: CGFloat = 10
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        configuration.label
            .foregroundStyle(prominent ? Theme.emberInk : Color.white)
            .background {
                if prominent {
                    shape.fill(Theme.ember)
                        .shadow(color: Theme.ember.opacity(0.35), radius: 8, y: 3)
                } else {
                    shape.fill(LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom))
                }
            }
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(prominent ? 0.35 : 0.14), .white.opacity(0.02)],
                                                       startPoint: .top, endPoint: .bottom)))
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Audio and video inputs, for the menu bar panel and the HUD.
enum InputDevices {
    static func microphones() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }
    static func cameras() -> [AVCaptureDevice] { CameraBubble.cameras() }

    /// The mic MacRec records from now: the chosen one if connected, else the system default.
    static func micName(_ s: AppSettings) -> String {
        if let id = s.micDeviceId, let d = AVCaptureDevice(uniqueID: id) { return d.localizedName }
        return AVCaptureDevice.default(for: .audio)?.localizedName ?? "Default microphone"
    }
    static func cameraName(_ s: AppSettings) -> String {
        if let id = s.cameraDeviceId, let d = AVCaptureDevice(uniqueID: id) { return d.localizedName }
        return AVCaptureDevice.default(for: .video)?.localizedName ?? "Default camera"
    }
}

/// The blinking record light.
struct RecordLight: View {
    var paused: Bool
    var size: CGFloat = 10
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Circle()
            .fill(paused ? Color.white.opacity(0.45) : Theme.ember)
            .frame(width: size, height: size)
            .shadow(color: paused ? .clear : Theme.ember.opacity(0.9), radius: size * 0.7)
            .overlay(Circle().stroke(paused ? Color.clear : Theme.ember.opacity(0.3), lineWidth: 3).padding(-3))
            .opacity(dim && !paused ? 0.4 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { dim = true }
            }
            .accessibilityHidden(true)
    }
}
