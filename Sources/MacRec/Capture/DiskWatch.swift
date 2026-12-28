import Foundation
import Combine
import CoreGraphics

/// Watches the free space on the recordings volume: every 5 s while recording, every minute otherwise. While
/// recording it warns as the space runs low (HUD, notification, web UI) and tells the recorder to stop and save
/// before the disk is full. Outside recording it notifies at most once a day when under 5 GB are free.
@MainActor
final class DiskWatch: ObservableObject {
    static let shared = DiskWatch()

    /// The latest reading. While recording: the recording's rate. Otherwise: a guess at the rate for the next
    /// recording, from Settings and the main display.
    @Published private(set) var reading: DiskSpace.Reading?

    // Seams for tests.
    var freeSpace: () -> Int64? = { DiskSpace.free(at: Paths.recordings) }
    var now: () -> Date = Date.init
    var written: (URL) -> Int64 = DiskSpace.folderBytes
    var notify: (String, String) -> Void = { Notifier.post($0, $1, always: true) }
    var idleRate: () -> Double = {
        let s = SettingsStore.shared.s
        let px = DiskWatch.mainDisplayPixels()
        let tracks = (s.recordSystemAudio ? 1 : 0) + (s.recordMic ? 1 : 0) + (s.liveCleanMic ? 1 : 0)
        return DiskSpace.typicalRate(width: px.width, height: px.height, fps: s.fps, hevc: s.codec == .hevc, audioTracks: tracks)
    }

    /// The main display's size in pixels (what a display recording captures), for the guess before recording.
    nonisolated static func mainDisplayPixels() -> (width: Int, height: Int) {
        let id = CGMainDisplayID()
        if let m = CGDisplayCopyDisplayMode(id) { return (m.pixelWidth, m.pixelHeight) }
        return (CGDisplayPixelsWide(id) * 2, CGDisplayPixelsHigh(id) * 2)
    }

    private var folder: URL?
    private var meter = DiskSpace.RateMeter()
    private var reserve = DiskSpace.Reserve()
    private var warned: DiskSpace.Level = .ok
    private var idleTimer: Timer?
    static let lastIdleWarningKey = "macrec.lowDiskWarnedAt"

    // MARK: Recording

    func beginRecording(folder: URL, settings: AppSettings) {
        self.folder = folder
        meter.reset()
        reserve = .forExport(settings)
        warned = .ok
        _ = sample(recordedSeconds: 0)
    }

    /// One reading while recording. Returns the level when it got worse since the last warning (the caller acts on
    /// `.full`); warnings for `.low` and `.veryLow` are sent here.
    @discardableResult
    func sample(recordedSeconds: Double) -> DiskSpace.Reading? {
        guard let folder, let free = freeSpace() else { return nil }
        let written = self.written(folder)
        // Recorded time, not wall-clock: a pause writes nothing, and counting it would make the rate too low.
        meter.add(t: recordedSeconds, bytes: written)
        let rate = meter.rate
        let r = DiskSpace.assess(free: free, reserve: reserve.bytes(rawBytes: written, seconds: recordedSeconds),
                                 bytesPerSecond: rate,
                                 reserveGrowth: (rate ?? 0) * reserve.perRawByte + reserve.perSecond)
        reading = r
        if r.level > warned {
            warned = r.level
            switch r.level {
            case .low: notify("Disk space is running low", "\(DiskSpace.timeLeftText(r)) for this recording.")
            case .veryLow: notify("Disk almost full", "\(DiskSpace.timeLeftText(r)). MacRec stops and saves the recording before it's full.")
            case .ok, .full: break   // full: the recorder says it, with the stop
            }
        }
        return r
    }

    /// Whether there's room for the export after a recording that was stopped for space: what it would need, by
    /// the settings, against what's free. The reserve was kept back for exactly this, so it only has to still be
    /// there, less the base (the moov and the file system's own needs) and plus a small margin.
    func roomToExport(rawBytes: Int64, seconds: Double) -> Bool {
        guard let free = freeSpace() else { return true }
        let need = reserve.bytes(rawBytes: rawBytes, seconds: seconds) - reserve.base
        return free - DiskSpace.exportMargin > need
    }

    func endRecording() {
        folder = nil
        meter.reset()
        checkIdle()
    }

    // MARK: Outside recording

    func startIdleChecks() {
        guard idleTimer == nil else { return }
        checkIdle()
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkIdle() } }
        RunLoop.main.add(t, forMode: .common)
        idleTimer = t
    }

    /// A reading for the next recording, and the once-a-day notification under 5 GB.
    /// - notify: false when a recording is about to start (it warns for itself, with the time left).
    func checkIdle(notify sendNote: Bool = true) {
        guard folder == nil, let free = freeSpace() else { return }
        let r = DiskSpace.assess(free: free, reserve: DiskSpace.minimumReserve, bytesPerSecond: idleRate())
        reading = r
        guard sendNote, free < DiskSpace.lowFreeBytes else { return }
        let d = Profile.defaults
        let last = d.object(forKey: Self.lastIdleWarningKey) as? Date ?? .distantPast
        guard now().timeIntervalSince(last) > 24 * 3600 else { return }
        d.set(now(), forKey: Self.lastIdleWarningKey)
        notify("Disk space is low", "\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free for recordings. Free up space in MacRec's Settings › Storage.")
    }
}
