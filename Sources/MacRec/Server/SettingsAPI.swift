import Foundation

// Settings over the API: the contract's flat object with slugs, mapped to and from `AppSettings`,
// whose enum raw values are display strings ("HEVC (smaller)").

/// Enums that the API names by a short slug instead of their raw (display) value.
protocol SlugEnum: CaseIterable, Equatable {
    var slug: String { get }
}
extension SlugEnum {
    init?(slug: String) {
        guard let v = Self.allCases.first(where: { $0.slug == slug }) else { return nil }
        self = v
    }
    static var slugs: [String] { allCases.map(\.slug) }
}

extension CaptureMode: SlugEnum {
    var slug: String { switch self { case .display: "display"; case .window: "window"; case .region: "region" } }
}
extension VideoCodec: SlugEnum {
    var slug: String { switch self { case .hevc: "hevc"; case .h264: "h264" } }
}
extension OutputScale: SlugEnum {
    var slug: String { switch self { case .native: "native"; case .p2160: "p2160"; case .p1440: "p1440"; case .p1080: "p1080" } }
}
extension ExportProfile: SlugEnum {
    var slug: String { switch self { case .share: "share"; case .web: "web"; case .archive: "archive" } }
}
extension AfterUpload: SlugEnum {
    var slug: String { switch self { case .keep: "keep"; case .deleteRaw: "deleteRaw"; case .deleteLocal: "deleteLocal" } }
}
/// Destinations; `.none` has no slug of its own (it's `null`).
extension UploadTarget {
    var destination: String? { switch self { case .none: nil; case .s3: "s3"; case .drive: "drive" } }
    init?(destination: String) {
        switch destination { case "s3": self = .s3; case "drive": self = .drive; default: return nil }
    }
}

/// Settings that live outside `AppSettings`.
struct SettingsExtras: Equatable, Sendable {
    var launchAtLogin: Bool
    var recordingsFolder: String
}

struct SecretFlags: Codable, Equatable, Sendable {
    var s3Secret: Bool
    var driveClientSecret: Bool
    var driveConnected: Bool
    init(s3Secret: Bool, driveClientSecret: Bool, driveConnected: Bool) {
        self.s3Secret = s3Secret; self.driveClientSecret = driveClientSecret; self.driveConnected = driveConnected
    }
    init(_ s: Secrets) {
        self.init(s3Secret: !s.s3Secret.isEmpty, driveClientSecret: !s.driveClientSecret.isEmpty, driveConnected: !s.driveRefreshToken.isEmpty)
    }
}

struct SettingsDTO: Encodable, Sendable, Equatable {
    // Recording
    let captureMode: String
    let fps: Int
    let codec: String
    let outputScale: String
    let countdown: Int
    let showCursor: Bool
    let clickHighlight: Bool
    let cameraBubble: Bool
    // Audio
    let recordSystemAudio: Bool
    let recordMic: Bool
    @Null var micDeviceId: String?
    let liveCleanMic: Bool
    let echoCancel: Bool
    let cleanAudio: Bool
    let rnnoiseEnabled: Bool
    let rnnoiseModelPath: String
    let normalizeLoudness: Bool
    let trimSilence: Bool
    let hardwareEncode: Bool
    let liveExport: Bool
    let liveExportOnlyOnPower: Bool
    let mixToSingleTrack: Bool
    // Auto-zoom
    let autoZoom: Bool
    let zoomLevel: Double
    let zoomOnlyBursts: Bool
    // Export
    let autoProcess: Bool
    let exportProfile: String
    // Uploads
    let uploadDrive: Bool
    let uploadS3: Bool
    let autoUpload: Bool
    let afterUpload: String
    let confirmDelete: Bool
    let copyLinkOnUpload: Bool
    @Null var copyLinkFrom: String?
    let s3Endpoint: String
    let s3Region: String
    let s3Bucket: String
    let s3Prefix: String
    let s3AccessKey: String
    let s3PathStyle: Bool
    let s3PublicBase: String
    let s3PresignHours: Int
    let driveClientId: String
    let driveFolderId: String
    let driveShareAnyone: Bool
    // Shortcuts
    let shortcutRecord: String
    let shortcutPause: String
    // Transcripts
    let transcribe: Bool
    @Null var transcribeLanguage: String?
    let transcribeTracks: String
    let liveCaptions: Bool
    // AI agents
    let agentsEnabled: Bool
    // Storage
    @Null var deleteRawAfterDays: Int?
    // App
    let launchAtLogin: Bool
    let notifyWhenDone: Bool
    let recordingsFolder: String
    let onboarded: Bool
    // Read-only
    let secrets: SecretFlags
}

enum SettingsMapping {
    static func dto(_ s: AppSettings, extras: SettingsExtras, secrets: SecretFlags) -> SettingsDTO {
        SettingsDTO(
            captureMode: s.captureMode.slug, fps: s.fps, codec: s.codec.slug, outputScale: s.outputScale.slug,
            countdown: s.countdown, showCursor: s.showCursor, clickHighlight: s.clickHighlight, cameraBubble: s.cameraBubble,
            recordSystemAudio: s.recordSystemAudio, recordMic: s.recordMic, micDeviceId: s.micDeviceId,
            liveCleanMic: s.liveCleanMic, echoCancel: s.echoCancel, cleanAudio: s.cleanAudio,
            rnnoiseEnabled: s.rnnoiseEnabled, rnnoiseModelPath: s.rnnoiseModelPath,
            normalizeLoudness: s.normalizeLoudness, trimSilence: s.trimSilence, hardwareEncode: s.hardwareEncode, liveExport: s.liveExport, liveExportOnlyOnPower: s.liveExportOnlyOnPower, mixToSingleTrack: s.mixToSingleTrack,
            autoZoom: s.autoZoom, zoomLevel: s.zoomLevel, zoomOnlyBursts: s.zoomOnlyBursts,
            autoProcess: s.autoProcess, exportProfile: s.exportProfile.slug,
            uploadDrive: s.driveOn, uploadS3: s.s3On, autoUpload: s.autoUpload, afterUpload: s.afterUploadMode.slug,
            confirmDelete: s.askBeforeDelete, copyLinkOnUpload: s.copyLinkOnUpload, copyLinkFrom: s.copyLinkFrom?.destination,
            s3Endpoint: s.s3Endpoint, s3Region: s.s3Region, s3Bucket: s.s3Bucket, s3Prefix: s.s3Prefix, s3AccessKey: s.s3AccessKey,
            s3PathStyle: s.s3PathStyle, s3PublicBase: s.s3PublicBase, s3PresignHours: s.s3PresignHours,
            driveClientId: s.driveClientID, driveFolderId: s.driveFolderID, driveShareAnyone: s.driveShareAnyone,
            shortcutRecord: s.recordShortcut.string, shortcutPause: s.pauseShortcut.string,
            transcribe: s.transcribe, transcribeLanguage: s.transcribeLanguage, transcribeTracks: s.transcribeTracks.rawValue,
            liveCaptions: s.liveCaptions, agentsEnabled: s.agentsEnabled,
            deleteRawAfterDays: s.deleteRawAfterDays,
            launchAtLogin: extras.launchAtLogin, notifyWhenDone: s.notifyWhenDone, recordingsFolder: extras.recordingsFolder,
            onboarded: s.onboarded == true, secrets: secrets)
    }

    /// Every key PATCH accepts (`secrets` is accepted and ignored).
    static let keys: [String] = [
        "captureMode", "fps", "codec", "outputScale", "countdown", "showCursor", "clickHighlight", "cameraBubble",
        "recordSystemAudio", "recordMic", "micDeviceId", "liveCleanMic", "echoCancel", "cleanAudio", "rnnoiseEnabled",
        "rnnoiseModelPath", "normalizeLoudness", "trimSilence", "hardwareEncode", "liveExport", "liveExportOnlyOnPower", "mixToSingleTrack", "autoZoom", "zoomLevel", "zoomOnlyBursts",
        "autoProcess", "exportProfile", "uploadDrive", "uploadS3", "autoUpload", "afterUpload", "confirmDelete",
        "copyLinkOnUpload", "copyLinkFrom", "s3Endpoint", "s3Region", "s3Bucket", "s3Prefix", "s3AccessKey", "s3PathStyle",
        "s3PublicBase", "s3PresignHours", "driveClientId", "driveFolderId", "driveShareAnyone", "shortcutRecord",
        "shortcutPause", "transcribe", "transcribeLanguage", "transcribeTracks", "liveCaptions", "agentsEnabled", "deleteRawAfterDays", "launchAtLogin", "notifyWhenDone", "recordingsFolder", "onboarded", "secrets",
    ]

    /// Applies a PATCH body. All or nothing: the first bad key throws and nothing changes.
    static func apply(_ patch: [String: JSONValue], to settings: inout AppSettings, extras: inout SettingsExtras) throws {
        var s = settings, x = extras
        for k in patch.keys.sorted() {
            let v = patch[k]!
            switch k {
            case "captureMode": s.captureMode = try slug(v, k)
            case "fps":
                let n = try int(v, k, 30...60)
                guard n == 30 || n == 60 else { throw bad(k, "must be 30 or 60") }
                s.fps = n
            case "codec": s.codec = try slug(v, k)
            case "outputScale": s.outputScale = try slug(v, k)
            case "countdown": s.countdown = try int(v, k, 0...10)
            case "showCursor": s.showCursor = try bool(v, k)
            case "clickHighlight": s.clickHighlight = try bool(v, k)
            case "cameraBubble": s.cameraBubble = try bool(v, k)
            case "recordSystemAudio": s.recordSystemAudio = try bool(v, k)
            case "recordMic": s.recordMic = try bool(v, k)
            case "micDeviceId":
                if v.isNull { s.micDeviceId = nil } else {
                    let id = try string(v, k)
                    s.micDeviceId = id.isEmpty ? nil : id
                }
            case "liveCleanMic": s.liveCleanMic = try bool(v, k)
            case "echoCancel": s.echoCancel = try bool(v, k)
            case "cleanAudio": s.cleanAudio = try bool(v, k)
            case "rnnoiseEnabled": s.rnnoiseEnabled = try bool(v, k)
            case "rnnoiseModelPath":
                let p = try string(v, k).trimmingCharacters(in: .whitespaces)
                guard p.isEmpty || p.hasPrefix("/") else { throw bad(k, "must be an absolute path, or \"\" for the bundled model") }
                s.rnnoiseModelPath = p
            case "normalizeLoudness": s.normalizeLoudness = try bool(v, k)
            case "trimSilence": s.trimSilence = try bool(v, k)
            case "hardwareEncode": s.hardwareEncode = try bool(v, k)
            case "liveExport": s.liveExport = try bool(v, k)
            case "liveExportOnlyOnPower": s.liveExportOnlyOnPower = try bool(v, k)
            case "mixToSingleTrack": s.mixToSingleTrack = try bool(v, k)
            case "autoZoom": s.autoZoom = try bool(v, k)
            case "zoomLevel": s.zoomLevel = try double(v, k, 1.2...3)
            case "zoomOnlyBursts": s.zoomOnlyBursts = try bool(v, k)
            case "autoProcess": s.autoProcess = try bool(v, k)
            case "exportProfile": s.exportProfile = try slug(v, k)
            case "uploadDrive": s.driveOn = try bool(v, k)
            case "uploadS3": s.s3On = try bool(v, k)
            case "autoUpload": s.autoUpload = try bool(v, k)
            case "afterUpload": s.afterUploadMode = try slug(v, k)
            case "confirmDelete": s.askBeforeDelete = try bool(v, k)
            case "copyLinkOnUpload": s.copyLinkOnUpload = try bool(v, k)
            case "copyLinkFrom":
                if v.isNull { s.copyLinkFrom = nil } else {
                    guard let t = v.string.flatMap(UploadTarget.init(destination:)) else { throw bad(k, "must be \"drive\", \"s3\" or null") }
                    s.copyLinkFrom = t
                }
            case "s3Endpoint": s.s3Endpoint = try string(v, k).trimmingCharacters(in: .whitespaces)
            case "s3Region": s.s3Region = try string(v, k).trimmingCharacters(in: .whitespaces)
            case "s3Bucket": s.s3Bucket = try string(v, k).trimmingCharacters(in: .whitespaces)
            case "s3Prefix": s.s3Prefix = try string(v, k)
            case "s3AccessKey": s.s3AccessKey = try string(v, k).trimmingCharacters(in: .whitespaces)
            case "s3PathStyle": s.s3PathStyle = try bool(v, k)
            case "s3PublicBase": s.s3PublicBase = try string(v, k).trimmingCharacters(in: .whitespaces)
            case "s3PresignHours": s.s3PresignHours = try int(v, k, 1...168)
            case "driveClientId": s.driveClientID = try string(v, k).trimmingCharacters(in: .whitespaces)
            case "driveFolderId": s.driveFolderID = try string(v, k).trimmingCharacters(in: .whitespaces)
            case "driveShareAnyone": s.driveShareAnyone = try bool(v, k)
            case "shortcutRecord": s.shortcutRecord = try shortcut(v, k)
            case "shortcutPause": s.shortcutPause = try shortcut(v, k)
            case "transcribe": s.transcribe = try bool(v, k)
            case "transcribeLanguage":
                if v.isNull { s.transcribeLanguage = nil } else {
                    let l = try string(v, k).trimmingCharacters(in: .whitespaces)
                    guard l.isEmpty || isLanguageTag(l) else { throw bad(k, "must be a language tag such as \"en-US\", or null for Automatic") }
                    s.transcribeLanguage = l.isEmpty ? nil : l
                }
            case "transcribeTracks":
                guard let t = v.string.flatMap(TranscribeTracks.init(rawValue:)) else { throw bad(k, "must be \"both\", \"voice\" or \"system\"") }
                s.transcribeTracks = t
            case "liveCaptions": s.liveCaptions = try bool(v, k)
            case "agentsEnabled": s.agentsEnabled = try bool(v, k)
            case "deleteRawAfterDays": s.deleteRawAfterDays = v.isNull ? nil : try int(v, k, 1...365)
            case "launchAtLogin": x.launchAtLogin = try bool(v, k)
            case "notifyWhenDone": s.notifyWhenDone = try bool(v, k)
            case "recordingsFolder":
                let p = try string(v, k).trimmingCharacters(in: .whitespaces)
                guard p.hasPrefix("/") else { throw bad(k, "must be an absolute path") }
                x.recordingsFolder = p
            case "onboarded": s.onboarded = try bool(v, k)
            case "secrets": continue   // read-only; secrets are set with PUT /api/secrets/*
            default:
                throw APIError(.bad_request, "\"\(k)\" isn't a setting.", fix: "Remove \"\(k)\" from the request.")
            }
        }
        if s.recordShortcut == s.pauseShortcut {
            throw bad(patch["shortcutPause"] != nil ? "shortcutPause" : "shortcutRecord", "can't be the same as the other shortcut")
        }
        settings = s; extras = x
    }

    // MARK: Value checks

    static func bad(_ key: String, _ why: String) -> APIError {
        APIError(.bad_request, "\"\(key)\" \(why).", fix: "Check the value of \"\(key)\".")
    }
    private static func bool(_ v: JSONValue, _ k: String) throws -> Bool {
        guard let b = v.bool else { throw bad(k, "must be true or false") }
        return b
    }
    private static func string(_ v: JSONValue, _ k: String) throws -> String {
        guard let s = v.string else { throw bad(k, "must be a string") }
        return s
    }
    private static func int(_ v: JSONValue, _ k: String, _ r: ClosedRange<Int>) throws -> Int {
        guard let n = v.int, r.contains(n) else { throw bad(k, "must be a whole number from \(r.lowerBound) to \(r.upperBound)") }
        return n
    }
    private static func double(_ v: JSONValue, _ k: String, _ r: ClosedRange<Double>) throws -> Double {
        guard let n = v.number, n.isFinite, r.contains(n) else { throw bad(k, "must be a number from \(r.lowerBound) to \(r.upperBound)") }
        return n
    }
    private static func slug<T: SlugEnum>(_ v: JSONValue, _ k: String) throws -> T {
        guard let s = v.string, let e = T(slug: s) else {
            throw bad(k, "must be one of " + T.slugs.map { "\"\($0)\"" }.joined(separator: ", "))
        }
        return e
    }
    private static func shortcut(_ v: JSONValue, _ k: String) throws -> String {
        guard let s = v.string, let sc = Shortcut(s) else {
            throw bad(k, "must look like \"cmd+shift+r\": cmd, shift, opt or ctrl (at least one of cmd, opt, ctrl), then one key")
        }
        return sc.string
    }
}
