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
    var cameraDeviceId: String?               // AVCaptureDevice.uniqueID; nil = the default camera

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
    @DefaultFalse var hardwareEncode = false   // Share and Web with the media engine: far less CPU, much bigger files
    var liveExportOn: Bool?                    // export while recording; nil = on
    @DefaultFalse var liveExportOnlyOnPower = false   // live export waits while on battery
    var exportProfile: ExportProfile = .share
    var rnnoiseModelPath = ""   // optional .rnnn model for ffmpeg arnndn; blank = the bundled sh.rnnn
    @DefaultFalse var rnnoiseEnabled = false   // "RNNoise (experimental)": off by default; arnndn's NaN output is guarded (Processor.dropNaN)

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

    // Added for the 0.2 API. Optional / DefaultFalse so settings saved by older builds still load.
    var shortcutRecord: String?               // "cmd+shift+r" style; nil = the default
    var shortcutPause: String?

    // Transcripts (0.3, macOS 26+). Optional so settings saved by older builds still load.
    var transcribeOn: Bool?                   // nil = on
    var transcribeLanguage: String?           // BCP-47; nil = Automatic (the Mac's language)
    var transcribeWhich: TranscribeTracks?    // nil = both
    var liveCaptionsOn: Bool?                 // captions in the HUD while recording (0.4); nil = off

    // AI agents (0.4). Optional so settings saved by older builds still load.
    var agentsOn: Bool?                       // agents may ask to record over MCP (Agents/); nil = off

    // Storage (0.3). Optional so settings saved by older builds still load.
    var deleteRawAfterDays: Int?              // delete a raw capture this many days after recording, once exported; nil = never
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

extension AppSettings {
    var transcribe: Bool { get { transcribeOn ?? true } set { transcribeOn = newValue } }
    var liveExport: Bool { get { liveExportOn ?? true } set { liveExportOn = newValue } }
    var transcribeTracks: TranscribeTracks { get { transcribeWhich ?? .both } set { transcribeWhich = newValue } }
    var liveCaptions: Bool { get { liveCaptionsOn ?? false } set { liveCaptionsOn = newValue } }
    var agentsEnabled: Bool { get { agentsOn ?? false } set { agentsOn = newValue } }
}

extension AppSettings {
    static let defaultRecordShortcut = "cmd+shift+r"
    static let defaultPauseShortcut = "cmd+shift+p"
    var recordShortcut: Shortcut { shortcutRecord.flatMap(Shortcut.init) ?? Shortcut(Self.defaultRecordShortcut)! }
    var pauseShortcut: Shortcut { shortcutPause.flatMap(Shortcut.init) ?? Shortcut(Self.defaultPauseShortcut)! }
}

struct Secrets: Codable, Equatable {
    var s3Secret = ""
    var driveClientSecret = ""
    var driveRefreshToken = ""

    init(s3Secret: String = "", driveClientSecret: String = "", driveRefreshToken: String = "") {
        self.s3Secret = s3Secret; self.driveClientSecret = driveClientSecret; self.driveRefreshToken = driveRefreshToken
    }
    /// A missing key reads as "" (an item written by another version still loads).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        s3Secret = try c.decodeIfPresent(String.self, forKey: .s3Secret) ?? ""
        driveClientSecret = try c.decodeIfPresent(String.self, forKey: .driveClientSecret) ?? ""
        driveRefreshToken = try c.decodeIfPresent(String.self, forKey: .driveRefreshToken) ?? ""
    }
}

/// `MACREC_PROFILE=<name>` (development and testing): keep settings, the library, and Keychain secrets apart from
/// the normal app, so a test build can't touch real data. Unset in normal use.
enum Profile {
    static let name: String? = {
        let v = ProcessInfo.processInfo.environment["MACREC_PROFILE"]?.filter { $0.isLetter || $0.isNumber || $0 == "-" } ?? ""
        if !v.isEmpty { return v }
        // `swift test` must never read or migrate the real settings, library or secrets.
        let proc = ProcessInfo.processInfo.processName
        if proc == "xctest" || proc.hasPrefix("swiftpm-testing-helper") || proc.hasSuffix("PackageTests") { return "tests" }
        return nil
    }()
    static let bundleID = Bundle.main.bundleIdentifier ?? "dev.phuzle.MacRec"
    /// UserDefaults for app settings (`.standard` unless a profile is set).
    nonisolated(unsafe) static let defaults: UserDefaults = name.flatMap { UserDefaults(suiteName: "\(bundleID).\($0)") } ?? .standard
    static var keychainService: String { name.map { "\(bundleID).\($0)" } ?? bundleID }
}

enum Paths {
    static var support: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(Profile.name.map { "MacRec-\($0)" } ?? "MacRec")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static let folderKey = "macrec.recordingsFolder"
    static var defaultRecordings: URL { FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("MacRec") }
    /// Where new recordings go. Existing ones remember their own parent folder, so changing this never strands them.
    static var recordings: URL {
        let u = Profile.defaults.string(forKey: folderKey).map { URL(fileURLWithPath: $0) } ?? defaultRecordings
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var hasCustomRecordings: Bool { Profile.defaults.string(forKey: folderKey) != nil }

    /// Sets where new recordings go (nil = the default). The folder is created if needed and must be writable.
    static func setRecordings(_ path: String?) throws {
        guard let path else { Profile.defaults.removeObject(forKey: folderKey); return }
        let u = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        guard u.path.hasPrefix("/") else { throw FolderError("Use an absolute path, such as /Users/you/Movies/MacRec.") }
        do { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        catch { throw FolderError("Couldn't create \(u.path): \(error.localizedDescription)") }
        guard FileManager.default.isWritableFile(atPath: u.path) else { throw FolderError("MacRec can't write to \(u.path).") }
        if u.path == defaultRecordings.standardizedFileURL.path { Profile.defaults.removeObject(forKey: folderKey) }
        else { Profile.defaults.set(u.path, forKey: folderKey) }
    }
    struct FolderError: LocalizedError { let errorDescription: String?; init(_ m: String) { errorDescription = m } }
}

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()
    private let key = "macrec.settings.v1"

    @Published var s: AppSettings { didSet { if s != oldValue { save() } } }
    /// Kept in the Keychain (one item, so a re-signed build asks at most once). Never sent by the API.
    /// Prefer `updateSecrets`, which says when the Keychain refused; a plain assignment saves too, and puts the
    /// old value back (with `secretsError`) if the write fails.
    @Published var secrets: Secrets { didSet { if !quiet, secrets != oldValue { commitSecrets(old: oldValue) } } }
    /// Set when the last Keychain write failed, so Settings can say so.
    @Published private(set) var secretsError: String?
    /// False when the Keychain item couldn't be read at launch (locked keychain, Deny on the prompt). Until a read
    /// works, the in-memory secrets may be missing some, so a save reads the item first and changes only its own field.
    private var secretsReadable = true
    private var quiet = false

    private init() {
        if let d = Profile.defaults.data(forKey: key), var v = try? JSONDecoder().decode(AppSettings.self, from: d) {
            // Before 0.1.0, arnndn ran only when a model path was set. Saved settings with a path and no switch keep RNNoise on.
            let saved = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
            if saved?["rnnoiseEnabled"] == nil, !v.rnnoiseModelPath.isEmpty { v.rnnoiseEnabled = true }
            s = v
        } else { s = AppSettings() }
        let loaded = SecretsVault.loadMigratingChecked()
        secrets = loaded.secrets
        secretsReadable = loaded.readable
    }

    private func save() {
        if let d = try? JSONEncoder().encode(s) { Profile.defaults.set(d, forKey: key) }
    }
    struct SecretsFailure: LocalizedError { let errorDescription: String? }

    /// Changes the secrets and saves them in the Keychain; throws (and keeps the old ones) if it refuses.
    func updateSecrets(_ change: (inout Secrets) -> Void) throws {
        var new = secrets
        change(&new)
        guard new != secrets else { return }
        let old = secrets
        setQuietly(new)
        commitSecrets(old: old)
        if let e = secretsError { throw SecretsFailure(errorDescription: e) }
    }

    private func setQuietly(_ v: Secrets) { quiet = true; secrets = v; quiet = false }

    private func commitSecrets(old: Secrets) {
        do {
            let saved = try SecretsVault.commit(old: old, new: secrets, readable: secretsReadable)
            secretsReadable = true
            secretsError = nil
            if saved != secrets { setQuietly(saved) }   // picked up the fields the launch read missed
        } catch {
            secretsError = error.localizedDescription
            setQuietly(old)   // memory says what the Keychain has, and a retry of the same value saves again
        }
    }
}

/// Secrets in the login Keychain. Before 0.2 they lived in a 0600 `secrets.json` in Application Support;
/// `loadMigrating` moves them over once and deletes the file only after the Keychain write succeeded.
enum SecretsVault {
    static let account = "secrets"
    static var legacyFile: URL { Paths.support.appendingPathComponent("secrets.json") }

    static func loadMigrating(file: URL = legacyFile, service: String = Profile.keychainService) -> Secrets {
        loadMigratingChecked(file: file, service: service).secrets
    }

    /// The saved secrets, and whether the Keychain item could be read. "No item" is readable (nothing saved yet);
    /// an error (locked keychain, Deny) is not, and then nothing is written: writing would replace the stored item
    /// with what little is known here, losing the other secrets.
    static func loadMigratingChecked(file: URL = legacyFile, service: String = Profile.keychainService,
                                     readStored: (String) throws -> Secrets? = { try SecretsVault.read(service: $0) },
                                     store: (Secrets, String) throws -> Void = { try SecretsVault.save($0, service: $1) })
        -> (secrets: Secrets, readable: Bool) {
        let stored: Secrets?, readable: Bool
        do { stored = try readStored(service); readable = true }
        catch {
            NSLog("MacRec: couldn't read the secrets from the Keychain: \(error.localizedDescription)")
            stored = nil; readable = false
        }
        guard let legacy = legacy(at: file) else { return (stored ?? Secrets(), readable) }
        let merged = overlay(legacy, on: stored ?? Secrets())
        // Couldn't read the Keychain: use the file's secrets for now and keep the file. The first save that can read
        // the Keychain moves them (commit), so the file can't later bring back secrets older than that save.
        guard readable else { return (merged, false) }
        do {
            try store(merged, service)
            if (try? readStored(service)) == merged { try? FileManager.default.removeItem(at: file) }   // keep the file unless it reads back
        } catch {
            NSLog("MacRec: couldn't move secrets to the Keychain, keeping secrets.json: \(error.localizedDescription)")
        }
        return (merged, true)
    }

    /// The secrets in a pre-0.2 `secrets.json`, if there is one.
    static func legacy(at file: URL) -> Secrets? {
        guard let d = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Secrets.self, from: d)
    }

    /// `base` with the legacy file's secrets over it: what's in the Keychain wins only where the file has nothing.
    static func overlay(_ legacy: Secrets, on base: Secrets) -> Secrets {
        var r = base
        if !legacy.s3Secret.isEmpty { r.s3Secret = legacy.s3Secret }
        if !legacy.driveClientSecret.isEmpty { r.driveClientSecret = legacy.driveClientSecret }
        if !legacy.driveRefreshToken.isEmpty { r.driveRefreshToken = legacy.driveRefreshToken }
        return r
    }

    /// Saves a change from `old` to `new`. If the item couldn't be read at launch (`readable` false), it is read now,
    /// with a legacy `secrets.json` moved in as at launch, and only the fields this change touched are applied to it,
    /// so the others survive. Returns what was saved.
    static func commit(old: Secrets, new: Secrets, readable: Bool, service: String = Profile.keychainService,
                       file: URL = legacyFile,
                       readStored: (String) throws -> Secrets? = { try SecretsVault.read(service: $0) },
                       store: (Secrets, String) throws -> Void = { try SecretsVault.save($0, service: $1) }) throws -> Secrets {
        if readable { try store(new, service); return new }
        let legacy = legacy(at: file)
        var base = try readStored(service) ?? Secrets()
        if let legacy { base = overlay(legacy, on: base) }
        let target = merge(stored: base, old: old, new: new)
        try store(target, service)
        if legacy != nil, (try? readStored(service)) == target { try? FileManager.default.removeItem(at: file) }
        return target
    }

    /// `stored` with the fields that differ between `old` and `new` set to `new`'s.
    static func merge(stored: Secrets, old: Secrets, new: Secrets) -> Secrets {
        var r = stored
        if new.s3Secret != old.s3Secret { r.s3Secret = new.s3Secret }
        if new.driveClientSecret != old.driveClientSecret { r.driveClientSecret = new.driveClientSecret }
        if new.driveRefreshToken != old.driveRefreshToken { r.driveRefreshToken = new.driveRefreshToken }
        return r
    }

    /// Throws only when the Keychain can't be read. An item that isn't valid JSON counts as no item: the next save
    /// replaces it, instead of every save failing on it.
    static func read(service: String = Profile.keychainService) throws -> Secrets? {
        guard let d = try Keychain.get(service: service, account: account) else { return nil }
        do { return try JSONDecoder().decode(Secrets.self, from: d) }
        catch {
            NSLog("MacRec: the Keychain item with the secrets isn't readable JSON, ignoring it: \(error.localizedDescription)")
            return nil
        }
    }

    static func save(_ s: Secrets, service: String = Profile.keychainService) throws {
        if s == Secrets() { try Keychain.delete(service: service, account: account); return }
        try Keychain.set(try JSONEncoder().encode(s), service: service, account: account)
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
