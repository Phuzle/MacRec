import Foundation

// The JSON shapes in docs/api.md ("Types"). Every optional is sent as null, never left out.

struct RecordingDTO: Encodable, Sendable, Equatable {
    struct Trim: Codable, Sendable, Equatable { let start: Double; let end: Double }
    struct Media: Encodable, Sendable, Equatable {
        @Null var final: String?
        @Null var raw: String?
        @Null var stream: String?
        @Null var thumb: String?
        @Null var log: String?
        @Null var captions: String?
    }
    let id: String
    let createdAt: Date
    let title: String
    let duration: Double
    let status: String
    let progress: Double
    @Null var error: String?
    @Null var note: String?
    let starred: Bool
    let hasMic: Bool
    let hasSystem: Bool
    let hasFinal: Bool
    let hasRaw: Bool
    let cloudOnly: Bool
    let sizeBytes: Int64
    @Null var trim: Trim?
    let links: [String: String]
    @Null var shareLink: String?
    @Null var transcript: TranscriptInfoDTO?
    struct StartedBy: Encodable, Sendable, Equatable { let app: String; @Null var client: String? }
    @Null var startedBy: StartedBy?
    let media: Media

    /// Reads the recording's folder to see which files exist.
    init(_ r: Recording) {
        let key = r.id.apiID
        let hasFinal = r.hasFinalFile, hasRaw = r.hasRawFile
        let cloudOnly = r.isCloudOnly
        let fm = FileManager.default
        id = key; createdAt = r.createdAt; title = r.title; duration = r.duration; status = r.status.rawValue
        progress = min(max(r.progress, 0), 1); error = r.error; note = r.note; starred = r.starred == true
        hasMic = r.hasMic; hasSystem = r.hasSystem; self.hasFinal = hasFinal; self.hasRaw = hasRaw; self.cloudOnly = cloudOnly
        sizeBytes = (hasFinal || hasRaw) ? r.sizeBytes : 0
        trim = (r.trimStart != nil || r.trimEnd != nil) ? Trim(start: r.trimStart ?? 0, end: r.trimEnd ?? r.duration) : nil
        links = r.links ?? [:]
        shareLink = r.shareLink
        transcript = r.transcript.map(TranscriptInfoDTO.init)
        startedBy = r.startedBy.map { StartedBy(app: $0.app, client: $0.client) }
        let jsonStamp = Self.stamp(TranscriptStore.jsonURL(r))
        let hasCaptions = r.transcript != nil && jsonStamp != nil
        // Versioned by modification time: a re-export or the subtitles going into it replaces the file, and a player
        // still reading the old one by byte ranges must load the new address instead.
        let finalStamp = r.processedURL.flatMap(Self.stamp)
        media = Media(final: hasFinal ? "/media/\(key)/final?v=\(finalStamp ?? 0)" : nil,
                      raw: hasRaw ? "/media/\(key)/raw" : nil,
                      stream: cloudOnly && r.isStreamable ? "/media/\(key)/stream" : nil,
                      thumb: (hasFinal || hasRaw || fm.fileExists(atPath: r.thumbURL.path)) ? "/media/\(key)/thumb.jpg" : nil,
                      log: fm.fileExists(atPath: r.logURL.path) ? "/media/\(key)/log" : nil,
                      captions: hasCaptions ? "/api/library/\(key)/transcript.vtt?v=\(jsonStamp ?? 0)-\(finalStamp ?? 0)" : nil)
    }
}

extension RecordingDTO {
    /// A file's modification time in milliseconds, for versioned addresses.
    static func stamp(_ url: URL) -> Int64? {
        guard let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        return Int64((d.timeIntervalSince1970 * 1000).rounded())
    }
}

extension UUID {
    /// Recording ids in URLs and JSON: lowercase. Parsing accepts either case.
    var apiID: String { uuidString.lowercased() }
}

struct RecorderStateDTO: Encodable, Sendable, Equatable {
    struct Mic: Encodable, Sendable, Equatable { let level: Double; @Null var warning: String? }
    let phase: String
    @Null var countdown: Int?
    let elapsed: Double
    let elapsedText: String
    @Null var lastError: String?
    let mic: Mic
    @Null var storage: DiskDTO?
    @Null var liveExport: LiveExportDTO?

    /// Equal apart from the clock, the mic level and the minutes left, which change all the time.
    func sameExceptTicking(_ o: RecorderStateDTO) -> Bool {
        phase == o.phase && countdown == o.countdown && lastError == o.lastError && mic.warning == o.mic.warning
            && storage?.level == o.storage?.level && liveExport?.text == o.liveExport?.text
    }
}

struct PermissionsDTO: Codable, Sendable, Equatable {
    let screen: String
    let microphone: String
    let camera: String
}

struct SourcesDTO: Encodable, Sendable {
    struct Display: Encodable, Sendable { let id: UInt32; let name: String; let width: Int; let height: Int }
    struct Window: Encodable, Sendable { let id: UInt32; let app: String; let title: String }
    struct Mic: Encodable, Sendable { let id: String; let name: String; let isDefault: Bool }
    struct Camera: Encodable, Sendable { let id: String; let name: String }
    let displays: [Display]
    let windows: [Window]
    let mics: [Mic]
    let cameras: [Camera]
}

/// Room left for recording: the level, and minutes left at the recording's rate (or, outside recording, at a guess
/// for the next one on the main display).
struct DiskDTO: Encodable, Sendable, Equatable {
    let freeBytes: Int64
    let reserveBytes: Int64
    let level: String                 // ok | low | veryLow | full
    @Null var minutesLeft: Int?

    init(_ r: DiskSpace.Reading) {
        freeBytes = r.freeBytes; reserveBytes = r.reserveBytes; level = r.level.rawValue; minutesLeft = r.minutesLeft
    }
}

/// Export while recording, during a recording: what it's doing and how much of the video is done.
struct LiveExportDTO: Encodable, Sendable, Equatable {
    let status: String            // working | waiting | upToDate
    @Null var text: String?       // "Exporting as you go" / "Export waiting (the Mac is busy)"
    let doneSeconds: Double
}

struct CleanupDTO: Encodable, Sendable {
    struct Item: Encodable, Sendable { let id: String; let title: String; let bytes: Int64; let createdAt: Date }
    struct Temp: Encodable, Sendable { let bytes: Int64; let count: Int }
    let uploaded: [Item]
    let raws: [Item]
    let driveCopies: [Item]
    let temp: Temp
    @Null var freedBytes: Int64?
    @Null var freedDriveBytes: Int64?

    init(_ o: Cleanup.Offer, freed: Int64? = nil, freedDrive: Int64? = nil) {
        func items(_ v: [Cleanup.Item]) -> [Item] { v.map { Item(id: $0.id.apiID, title: $0.title, bytes: $0.bytes, createdAt: $0.createdAt) } }
        uploaded = items(o.uploaded); raws = items(o.raws); driveCopies = items(o.driveCopies)
        temp = Temp(bytes: o.tempBytes, count: o.tempCount); freedBytes = freed; freedDriveBytes = freedDrive
    }
}

struct StorageDTO: Encodable, Sendable {
    struct Local: Encodable, Sendable { let usedBytes: Int64; let freeBytes: Int64; let count: Int; @Null var disk: DiskDTO? }
    struct Drive: Encodable, Sendable {
        let usedBytes: Int64; @Null var limitBytes: Int64?; let appBytes: Int64; let appCount: Int
        var level = "ok"               // ok | low | full (a typical recording no longer fits)
        var typicalBytes: Int64 = 0    // the size of a typical upload, as the level counts it
    }
    struct S3: Encodable, Sendable { let usedBytes: Int64; let count: Int }
    let local: Local
    @Null var drive: Drive?
    @Null var s3: S3?
    let errors: [String: String]
}

struct AboutDTO: Encodable, Sendable {
    struct FFmpegInfo: Encodable, Sendable { let path: String; let version: String }
    struct Folders: Encodable, Sendable { let recordings: String; let support: String }
    var apiVersion = 1
    let version: String
    @Null var ffmpeg: FFmpegInfo?
    let folders: Folders
    let port: Int
    var docs = "https://docs.phuzle.com/macrec"
}

struct HelloDTO: Encodable, Sendable { let state: RecorderStateDTO; let permissions: PermissionsDTO }
struct LibraryDTO: Encodable, Sendable { let items: [RecordingDTO] }
struct TestResultDTO: Encodable, Sendable { let ok: Bool; let message: String }
struct PermissionRequestDTO: Encodable, Sendable { let permissions: PermissionsDTO; let openedSystemSettings: Bool }
