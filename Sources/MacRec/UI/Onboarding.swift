import SwiftUI
import AVFoundation
import ServiceManagement

/// First-run guide: welcome → permissions → sound → where copies go → ready. Shown once.
struct OnboardingView: View {
    @EnvironmentObject var store: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var step = min(UserDefaults.standard.integer(forKey: "macrec.onboardStep"), 4)
    @State private var screenOK = ScreenPermission.granted
    @State private var askedScreen = false
    @State private var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var camStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var launchAtLogin = true
    @StateObject private var preview = MicPreview()
    private let last = 4
    private var requiredOK: Bool { screenOK && micStatus == .authorized }
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: welcome
                case 1: permissions
                case 2: sound
                case 3: copies
                default: ready
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 44).padding(.top, 28)
            Divider()
            HStack {
                HStack(spacing: 6) {
                    ForEach(0...last, id: \.self) { i in
                        Capsule().fill(i == step ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: i == step ? 18 : 7, height: 7)
                    }
                }
                Spacer()
                if step > 0 { Button("Back") { step -= 1 } }
                if step < last {
                    Button(step == 0 ? "Get started" : "Continue") { step += 1 }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(step == 1 && !requiredOK).help(step == 1 && !requiredOK ? "Allow Screen Recording and Microphone to continue" : "")
                }
                else {
                    Button("Open Settings") { finish(); Windows.open("settings", openWindow) }
                    Button("Done") { finish() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 720, height: 600)
        .background(FloatingWindow())
        .onChange(of: step) { _, n in
            UserDefaults.standard.set(n, forKey: "macrec.onboardStep")
            if n == 2 { preview.start() } else { preview.stop() }
        }
        .onChange(of: store.s.recordMic) { _, on in if on && step == 2 { preview.start() } else { preview.stop() } }
        .onAppear { if step == 2 { preview.start() } }
        .onDisappear { preview.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshPerms() }
        .onReceive(poll) { _ in if step == 1 { refreshPerms() } }
    }

    // MARK: steps

    private var welcome: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("Welcome to MacRec").font(.system(size: 34, weight: .bold))
            Text("Record your screen, your voice and your meetings. Clean audio and sharing links come built in.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
            HStack(alignment: .top, spacing: 12) {
                feature("Any resolution", "Native Retina, 6K or ultrawide, or scale down.")
                feature("Clear audio", "Mic and system sound on separate tracks, then cleaned.")
                feature("Share fast", "Upload to Google Drive or S3 and copy the link.")
            }.padding(.top, 12)
        }
    }

    private func feature(_ t: String, _ d: String) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(t).font(.title3.weight(.semibold)); Text(d).font(.callout).foregroundStyle(.secondary) }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 12) {
            header("Allow what MacRec needs", "macOS asks for each one. Nothing leaves your Mac unless you set up an upload.")
            permRow("display", "Screen Recording", "Needed to capture the screen and system sound. Quit and reopen MacRec after allowing.", screenOK, required: true) {
                UserDefaults.standard.set(true, forKey: "macrec.askedScreen"); askedScreen = true; CGRequestScreenCaptureAccess()
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            }
            if askedScreen && !screenOK {
                HStack {
                    Text("Already switched it on in System Settings? macOS only applies it after MacRec restarts.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Quit & reopen") { ScreenPermission.relaunch() }
                }
            }
            permRow("mic", "Microphone", "For your voice in meetings and tutorials.", micStatus == .authorized, required: true) {
                Task { _ = await AVCaptureDevice.requestAccess(for: .audio); refreshPerms() }
            }
            if !requiredOK { Text("Screen Recording and Microphone are required to continue.").font(.callout).foregroundStyle(.orange) }
            permRow("video", "Camera · optional", "Only for the face bubble.", camStatus == .authorized, required: false) {
                Task { _ = await AVCaptureDevice.requestAccess(for: .video); refreshPerms() }
            }
        }
    }

    private func permRow(_ icon: String, _ title: String, _ detail: String, _ ok: Bool, required: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).frame(width: 34, height: 34).background(RoundedRectangle(cornerRadius: 9).fill(.quaternary))
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.title3.weight(.semibold)); Text(detail).font(.callout).foregroundStyle(.secondary) }
            Spacer()
            if ok { HStack(spacing: 6) { badge(true, size: 20); Text("Allowed").foregroundStyle(.green) } }
            else { Button("Allow…", action: action).buttonStyle(.borderedProminent).tint(required ? .accentColor : .gray) }
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
    }

    private var sound: some View {
        VStack(alignment: .leading, spacing: 12) {
            header("Set up your sound", "Two separate tracks, so your voice and the other side can each be cleaned.")
            choice("mic.fill", "My microphone", "Your voice, on its own track.", $store.s.recordMic)
            if store.s.recordMic {
                HStack(spacing: 10) {
                    Text("Say something").font(.callout).foregroundStyle(.secondary)
                    LevelBar(level: preview.level)
                }.padding(.horizontal, 14)
            }
            choice("speaker.wave.2.fill", "System audio", "The other side of calls, videos and app sounds.", $store.s.recordSystemAudio)
            choice("waveform", "Clean my voice automatically", "Removes noise and echo and levels the volume. The original is always kept. Tip: headphones give the cleanest result in calls.", $store.s.cleanAudio)
        }
    }

    private var copies: some View {
        VStack(alignment: .leading, spacing: 12) {
            header("Where should copies go?", "Recordings are always saved on your Mac (change the folder in Settings → General). Also upload each one after it's processed. Pick as many as you like.")
            VStack(spacing: 10) {
                choice("externaldrive.badge.icloud", "Google Drive", "Sign in with your Google account in Settings → Upload.", $store.s.driveOn)
                choice("shippingbox.fill", "S3 storage", "AWS, Cloudflare R2, Backblaze, MinIO, Wasabi. Add keys in Settings → Upload.", $store.s.s3On)
            }
            card {
                Toggle("Upload automatically after processing", isOn: $store.s.autoUpload).disabled(!store.s.hasUploadTarget)
            }.opacity(store.s.hasUploadTarget ? 1 : 0.5)
            Text(store.s.hasUploadTarget ? "You can finish the sign-in or keys later. Until then, recordings just stay on your Mac."
                                         : "Skip this if you only want local files. You can add uploads any time in Settings → Upload.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) { badge(true, size: 40); Text("You're ready to record").font(.system(size: 30, weight: .bold)) }
            Text("MacRec lives in your menu bar. Here is the whole flow.").font(.body).foregroundStyle(.secondary)
            step("1", "Start", "Click the dot in the menu bar, or press", keys: "⌘⇧R")
            step("2", "Stop", "Press the same shortcut again. Pause and resume with", keys: "⌘⇧P")
            step("3", "Share", "The Library opens, cleans the audio, and uploads if you set it up.", keys: nil)
            Spacer(minLength: 6)
            Toggle(isOn: $launchAtLogin) {
                HStack(spacing: 12) {
                    Image(systemName: "power").font(.system(size: 18, weight: .semibold)).frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.accentColor)).foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Start MacRec when I log in").font(.title3.weight(.semibold))
                        Text("So the shortcut always works. Change it anytime in Settings → General.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.switch).padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.10)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor.opacity(0.6), lineWidth: 1.5))
        }
    }

    // MARK: pieces

    private func header(_ t: String, _ d: String) -> some View {
        VStack(alignment: .leading, spacing: 6) { Text(t).font(.system(size: 30, weight: .bold)); Text(d).font(.body).foregroundStyle(.secondary) }.padding(.bottom, 4)
    }
    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c().padding(12).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
    }
    /// A whole-card toggle with an icon and a checkmark, in the style of the mockup.
    private func choice(_ icon: String, _ title: String, _ detail: String, _ on: Binding<Bool>, vertical: Bool = false) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon).font(.system(size: 18)).frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.secondary.opacity(0.18)))
                    .foregroundStyle(on.wrappedValue ? Color.primary : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title3.weight(.semibold))
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                badge(on.wrappedValue)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .topLeading).contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on.wrappedValue ? Color.secondary.opacity(0.6) : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
    }

    /// A drawn check badge (filled circle + bold tick) so it never reads as a text glyph.
    private func badge(_ on: Bool, size: CGFloat = 24) -> some View {
        ZStack {
            Circle().fill(on ? Color.green : Color.clear)
            Circle().strokeBorder(on ? Color.clear : Color.secondary.opacity(0.5), lineWidth: 1.5)
            if on { Image(systemName: "checkmark").font(.system(size: size * 0.5, weight: .heavy)).foregroundStyle(.white) }
        }.frame(width: size, height: size)
    }

    private func keycaps(_ k: String) -> some View {
        Text(k).font(.system(size: 17, design: .monospaced).weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.25)))
    }

    private func step(_ n: String, _ t: String, _ d: String, keys: String?) -> some View {
        HStack(spacing: 12) {
            Text(n).font(.title3.weight(.semibold)).foregroundStyle(.white).frame(width: 26, height: 26).background(Circle().fill(Color.accentColor))
            VStack(alignment: .leading, spacing: 2) {
                Text(t).font(.title3.weight(.semibold))
                HStack(spacing: 5) { Text(d).font(.body).foregroundStyle(.secondary); if let keys { keycaps(keys) } }
            }
            Spacer()
        }.padding(10).background(RoundedRectangle(cornerRadius: 10).fill(.background.secondary))
    }

    private func refreshPerms() {
        screenOK = ScreenPermission.granted
        micStatus = AVCaptureDevice.authorizationStatus(for: .audio); camStatus = AVCaptureDevice.authorizationStatus(for: .video)
    }

    private func finish() {
        store.s.onboarded = true
        UserDefaults.standard.removeObject(forKey: "macrec.onboardStep")
        do { if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {}
        dismiss()
    }
}

/// Keeps the guide above System Settings, so it can't get lost behind it (the app has no Dock icon to click).
private struct FloatingWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { v.window?.level = .floating; v.window?.makeKeyAndOrderFront(nil) }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}
