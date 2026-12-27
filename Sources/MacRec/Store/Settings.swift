import Foundation
import SwiftUI

enum CaptureMode: String, Codable, CaseIterable, Identifiable {
    case display = "Display", window = "Window", region = "Region"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .display: return "display"
        case .window: return "macwindow"
        case .region: return "rectangle.dashed"
        }
    }
}

enum OutputScale: String, Codable, CaseIterable, Identifiable {
    case native = "Native (full pixels)", p2160 = "Max 4K", p1440 = "Max 1440p", p1080 = "Max 1080p"
    var id: String { rawValue }
    /// Max height of the longest-side-aware fit box, nil = native.
    var maxPixels: (w: Int, h: Int)? {
        switch self {
        case .native: return nil
        case .p2160: return (3840, 2160)
        case .p1440: return (2560, 1440)
        case .p1080: return (1920, 1080)
        }
    }
}

enum VideoCodec: String, Codable, CaseIterable, Identifiable {
    case hevc = "HEVC (smaller)", h264 = "H.264 (compatible)"
    var id: String { rawValue }
}

enum ExportProfile: String, Codable, CaseIterable, Identifiable {
    case share = "Share — 1080p H.264, small"
    case web = "Web — 1440p H.264, fast-start"
    case archive = "Archive — native HEVC, high quality"
    var id: String { rawValue }
}

enum AfterUpload: String, Codable, CaseIterable, Identifiable {
    case keep = "Keep everything on this Mac"
    case deleteRaw = "Delete the raw capture, keep the exported video"
    case deleteLocal = "Delete the local copy, stream from the cloud"
    var id: String { rawValue }
}

enum UploadTarget: String, Codable, CaseIterable, Identifiable {
    case none = "Off", s3 = "S3 / R2 / B2 / MinIO", drive = "Google Drive"
    var id: String { rawValue }
}

struct AppSettings: Codable, Equatable {
    // Capture
    var captureMode: CaptureMode = .display
    var recordSystemAudio = true
    var recordMic = true
    var micDeviceId: String?                  // AVCaptureDevice.uniqueID; nil = the system default input
    var showCursor = true
    var fps = 60
    var outputScale: OutputScale = .native
    var codec: VideoCodec = .hevc
    var countdown = 3
    var cameraBubble = false

    var notifyWhenDone = true
    var copyLinkOnUpload = true

    // Processing
    var autoProcess = true
    var cleanAudio = true
    var echoCancel = true
    var normalizeLoudness = true
    var mixToSingleTrack = true
    var trimSilence = false
    var autoZoom = true
    var zoomLevel = 1.8
    var clickHighlight = true
    @DefaultFalse var liveCleanMic = false   // extra live-cleaned mic track in the raw recording
    @DefaultFalse var zoomOnlyBursts = false   // only zoom when several clicks happen close together
    var exportProfile: ExportProfile = .share
    var rnnoiseModelPath = ""   // optional .rnnn model for ffmpeg arnndn; blank = the bundled sh.rnnn
    @DefaultFalse var rnnoiseEnabled = false   // "RNNoise (experimental)": arnndn can produce NaN audio, so off by default

    // Upload
    var autoUpload = false
    var uploadTarget: UploadTarget = .none
    var deleteLocalAfterUpload = false        // legacy; superseded by afterUpload
    // Newer fields are optional so settings saved by older builds still load.
    var uploadDrive: Bool?
    var uploadS3: Bool?
    var afterUpload: AfterUpload?
    var confirmDelete: Bool?
    var copyLinkFrom: UploadTarget?
    var onboarded: Bool?                      // first-run guide finished

    // S3
    var s3Endpoint = ""          // blank = AWS. e.g. https://<acct>.r2.cloudflarestorage.com
    var s3Region = "us-east-1"
    var s3Bucket = ""
    var s3Prefix = "macrec/"
    var s3AccessKey = ""
    var s3PathStyle = false
    var s3PublicBase = ""        // optional CDN/public URL base; otherwise a presigned link is made
    var s3PresignHours = 168

    // Drive
    var driveClientID = ""
    var driveFolderID = ""
    var driveShareAnyone = true
}

extension AppSettings {
    /// Destinations are multi-select. Older settings had a single `uploadTarget`; it seeds these until saved.
    var driveOn: Bool {
        get { uploadDrive ?? (uploadTarget == .drive) }
        set { let s3 = s3On; uploadDrive = newValue; uploadS3 = s3 }
    }
    var s3On: Bool {
        get { uploadS3 ?? (uploadTarget == .s3) }
        set { let d = driveOn; uploadS3 = newValue; uploadDrive = d }
    }
    var targets: [UploadTarget] { (driveOn ? [.drive] : []) + (s3On ? [.s3] : []) }
    var hasUploadTarget: Bool { !targets.isEmpty }
    var afterUploadMode: AfterUpload {
        get { afterUpload ?? (deleteLocalAfterUpload ? .deleteRaw : .keep) }
        set { afterUpload = newValue }
    }
    var askBeforeDelete: Bool { get { confirmDelete ?? true } set { confirmDelete = newValue } }
    var linkToCopy: UploadTarget {
        get { copyLinkFrom ?? targets.first ?? .none }
        set { copyLinkFrom = newValue }
    }
}

struct Secrets: Codable {
    var s3Secret = ""
    var driveClientSecret = ""
    var driveRefreshToken = ""
}

enum Paths {
    static var support: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacRec")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static let folderKey = "macrec.recordingsFolder"
    static var defaultRecordings: URL { FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("MacRec") }
    /// Where new recordings go. Existing ones remember their own parent folder, so changing this never strands them.
    static var recordings: URL {
        let u = UserDefaults.standard.string(forKey: folderKey).map { URL(fileURLWithPath: $0) } ?? defaultRecordings
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var recordingsDisplay: String { recordings.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
}

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()
    private let key = "macrec.settings.v1"
    private var secretsURL: URL { Paths.support.appendingPathComponent("secrets.json") }

    @Published var s: AppSettings { didSet { if s != oldValue { save() } } }
    @Published var secrets: Secrets { didSet { saveSecrets() } }

    private init() {
        if let d = UserDefaults.standard.data(forKey: key), var v = try? JSONDecoder().decode(AppSettings.self, from: d) {
            // Before 0.1.0, arnndn ran only when a model path was set. Saved settings with a path and no switch keep RNNoise on.
            let saved = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
            if saved?["rnnoiseEnabled"] == nil, !v.rnnoiseModelPath.isEmpty { v.rnnoiseEnabled = true }
            s = v
        } else { s = AppSettings() }
        if let d = try? Data(contentsOf: Paths.support.appendingPathComponent("secrets.json")),
           let v = try? JSONDecoder().decode(Secrets.self, from: d) {
            secrets = v
        } else { secrets = Secrets() }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: key) }
    }
    // Secrets live in a 0600 file (ad-hoc signed sideload builds would re-prompt for Keychain on every rebuild).
    private func saveSecrets() {
        guard let d = try? JSONEncoder().encode(secrets) else { return }
        try? d.write(to: secretsURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secretsURL.path)
    }
}

/// Bool that decodes as false when the key is missing, so adding settings doesn't wipe saved ones.
@propertyWrapper struct DefaultFalse: Codable, Equatable {
    var wrappedValue: Bool
    init(wrappedValue: Bool) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws { wrappedValue = (try? decoder.singleValueContainer().decode(Bool.self)) ?? false }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(wrappedValue) }
}
extension KeyedDecodingContainer {
    func decode(_ type: DefaultFalse.Type, forKey key: Key) throws -> DefaultFalse {
        try decodeIfPresent(type, forKey: key) ?? DefaultFalse(wrappedValue: false)
    }
}
