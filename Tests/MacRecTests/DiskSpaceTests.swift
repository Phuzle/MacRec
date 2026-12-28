import Testing
import Foundation
@testable import MacRec

@Suite struct DiskLevelTests {
    let gb: Int64 = 1_000_000_000
    let mbps10 = 1_250_000.0   // 10 Mb/s in bytes a second

    @Test func levelsByTimeLeft() {
        // 1 GB reserve, 10 Mb/s: 1.25 MB/s, so 1 GB of headroom lasts 800 s.
        func level(_ free: Int64) -> DiskSpace.Level { DiskSpace.assess(free: free, reserve: gb, bytesPerSecond: mbps10).level }
        #expect(level(10 * gb) == .ok, "7200 s left, over 5 GB free")
        #expect(level(gb + Int64(mbps10 * 800)) == .low, "800 s left: under 15 min")
        #expect(level(gb + Int64(mbps10 * 200)) == .veryLow, "200 s: under 5 min")
        #expect(level(gb + Int64(mbps10 * 30)) == .full, "30 s: under a minute, stop")
        #expect(level(gb) == .full, "at the reserve")
        #expect(level(gb / 2) == .full, "under the reserve")
    }

    @Test func underFiveGBIsLowEvenWhenTheRateIsSmall() {
        let r = DiskSpace.assess(free: 4 * gb, reserve: gb, bytesPerSecond: 1_000)
        #expect(r.level == .low)
        let unknown = DiskSpace.assess(free: 4 * gb, reserve: gb, bytesPerSecond: nil)
        #expect(unknown.level == .low && unknown.secondsLeft == nil)
        #expect(DiskSpace.assess(free: 50 * gb, reserve: gb, bytesPerSecond: nil).level == .ok)
    }

    @Test func aGrowingReserveShortensTheTimeLeft() {
        // Auto-zoom doubles what each recorded byte needs: half the time.
        let flat = DiskSpace.assess(free: 3 * gb, reserve: gb, bytesPerSecond: mbps10)
        let growing = DiskSpace.assess(free: 3 * gb, reserve: gb, bytesPerSecond: mbps10, reserveGrowth: mbps10)
        #expect(abs((flat.secondsLeft ?? 0) - 1600) < 0.01)
        #expect(abs((growing.secondsLeft ?? 0) - 800) < 0.01)
        #expect(growing.minutesLeft == 13)
    }

    @Test func reserveFollowsTheExportSettings() {
        var s = AppSettings()
        s.autoProcess = true; s.autoZoom = true; s.exportProfile = .share; s.echoCancel = true; s.transcribe = true
        let r = DiskSpace.Reserve.forExport(s)
        #expect(abs(r.perRawByte - 1.35) < 1e-9, "zoom render + a Share export")
        #expect(r.perSecond == 3 * 48_000 * 4 + 2 * 16_000 * 2)
        #expect(r.bytes(rawBytes: 0, seconds: 0) == DiskSpace.minimumReserve, "never under 1 GB")
        #expect(r.bytes(rawBytes: 10 * gb, seconds: 0) == 200_000_000 + Int64(13.5 * Double(gb)))
        s.exportProfile = .archive; s.autoZoom = false; s.trimSilence = false; s.liveExport = false
        #expect(abs(DiskSpace.Reserve.forExport(s).perRawByte - 0.8) < 1e-9)
        s.liveExport = true
        #expect(abs(DiskSpace.Reserve.forExport(s).perRawByte - 1.6) < 1e-9, "export while recording: the joined pieces sit next to the export")
        s.autoProcess = false; s.transcribe = false
        #expect(DiskSpace.Reserve.forExport(s) == DiskSpace.Reserve(), "nothing runs after: only the base")
    }

    @Test func rateOverTheLastThirtySeconds() {
        var m = DiskSpace.RateMeter(window: 30)
        m.add(t: 0, bytes: 0)
        m.add(t: 2, bytes: 2_000)
        #expect(m.rate == nil, "under 5 s of samples")
        for t in stride(from: 5.0, through: 60, by: 5) { m.add(t: t, bytes: Int64(t * 1_000)) }
        #expect(m.rate == 1_000)
        // It speeds up: the window forgets the slow start.
        for t in stride(from: 65.0, through: 100, by: 5) { m.add(t: t, bytes: 60_000 + Int64((t - 60) * 4_000)) }
        #expect(abs((m.rate ?? 0) - 4_000) < 1)
        #expect(m.samples.first!.t >= 65)
    }

    @Test func typicalRateMatchesTheEngine() {
        // 2940×1912 at 60 fps, H.264: 0.08 bit a pixel = 26.98 Mb/s; and two audio tracks.
        let r = DiskSpace.typicalRate(width: 2940, height: 1912, fps: 60, hevc: false, audioTracks: 2)
        #expect(abs(r - (Double(2940 * 1912 * 60) * 0.08 + 384_000) / 8) < 1)
        #expect(RecordingEngine.videoBitrate(width: 640, height: 480, fps: 30, hevc: true) == 4_000_000, "4 Mb/s floor")
    }

    @Test func timeLeftWords() {
        #expect(DiskSpace.timeLeftText(.init(freeBytes: 0, reserveBytes: 0, secondsLeft: 14 * 60 + 10, level: .low)) == "About 14 minutes of space left")
        #expect(DiskSpace.timeLeftText(.init(freeBytes: 0, reserveBytes: 0, secondsLeft: 20, level: .full)) == "Less than a minute of space left")
    }
}

@MainActor @Suite(.serialized) struct DiskWatchTests {
    final class Fake { var free: Int64 = 0; var t = Date(timeIntervalSince1970: 0); var notes: [String] = [] }

    func watch(_ f: Fake) -> DiskWatch {
        let w = DiskWatch()
        w.freeSpace = { f.free }
        w.now = { f.t }
        w.notify = { title, _ in f.notes.append(title) }
        w.idleRate = { 1_250_000 }
        return w
    }

    func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-disk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test func warnsOnceAtEachLevelAndReportsFull() {
        let f = Fake(), w = watch(f)
        var bytes: Int64 = 0
        w.written = { _ in bytes }
        var s = AppSettings(); s.autoProcess = false; s.transcribe = false   // reserve: the 1 GB minimum
        f.free = 2_000_000_000
        w.beginRecording(folder: URL(fileURLWithPath: "/nonexistent"), settings: s)
        // 1 MB a second, sampled every 5 s: 1 GB of headroom lasts 1000 s.
        var levels: [DiskSpace.Level] = [], recorded = 0.0
        for _ in 0..<400 {
            recorded += 5
            bytes += 5_000_000; f.free -= 5_000_000
            guard let r = w.sample(recordedSeconds: recorded) else { continue }
            levels.append(r.level)
            if r.level == .full { break }
        }
        #expect(levels.first == .low, "2 GB free is under 5 GB: low from the start")
        #expect(levels.contains(.veryLow))
        #expect(levels.last == .full, "stops while ~1 min of space is left above the reserve")
        #expect((w.reading?.freeBytes ?? 0) > 1_000_000_000, "the reserve is still there")
        #expect(f.notes == ["Disk space is running low", "Disk almost full"], "one notification per level")
    }

    @Test func pauseDoesNotLowerTheRate() {
        let f = Fake(), w = watch(f)
        var bytes: Int64 = 0
        w.written = { _ in bytes }
        var s = AppSettings(); s.autoProcess = false; s.transcribe = false
        f.free = 50_000_000_000
        w.beginRecording(folder: URL(fileURLWithPath: "/nonexistent"), settings: s)
        // 10 MB/s for 20 s, a 10-minute pause (wall clock moves, nothing is written), then 10 s more.
        for i in 1...4 { bytes += 50_000_000; f.t = f.t.addingTimeInterval(5); w.sample(recordedSeconds: Double(i * 5)) }
        f.t = f.t.addingTimeInterval(600)
        for i in 5...6 { bytes += 50_000_000; f.t = f.t.addingTimeInterval(5); w.sample(recordedSeconds: Double(i * 5)) }
        let rate = w.reading?.bytesPerSecond ?? 0
        #expect(abs(rate - 10_000_000) < 100_000, "rate after a pause: \(rate)")
    }

    @Test func noRateYetIsNotAMinuteLeft() {
        let r = DiskSpace.assess(free: 4_000_000_000, reserve: 1_000_000_000, bytesPerSecond: nil)
        #expect(r.level == .low && r.secondsLeft == nil, "under 5 GB, no rate yet: low, time unknown")
    }

    @Test func idleWarningAtMostOnceADay() {
        let f = Fake(), w = watch(f)
        let key = DiskWatch.lastIdleWarningKey
        let old = Profile.defaults.object(forKey: key)
        defer { Profile.defaults.set(old, forKey: key) }
        Profile.defaults.removeObject(forKey: key)
        f.t = Date()
        f.free = 4_000_000_000
        w.checkIdle()
        w.checkIdle()
        #expect(f.notes.count == 1)
        f.t = f.t.addingTimeInterval(25 * 3600)
        w.checkIdle()
        #expect(f.notes.count == 2)
        f.free = 900_000_000
        w.checkIdle()
        #expect(w.reading?.level == .full, "under the 1 GB reserve: Record is disabled")
        f.t = f.t.addingTimeInterval(25 * 3600)
        w.checkIdle(notify: false)
        #expect(f.notes.count == 2, "the check before a recording doesn't notify: the recording warns for itself")
    }

    @Test func roomToExportAfterAStop() throws {
        let f = Fake(), w = watch(f), dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var s = AppSettings(); s.autoProcess = true; s.autoZoom = true; s.exportProfile = .share; s.echoCancel = false; s.transcribe = false
        w.beginRecording(folder: dir, settings: s)
        f.free = 2_000_000_000
        #expect(!w.roomToExport(rawBytes: 4_000_000_000, seconds: 600), "the zoom render alone needs 4 GB")
        f.free = 20_000_000_000
        #expect(w.roomToExport(rawBytes: 4_000_000_000, seconds: 600))
    }

    /// The stop fires with about a minute of writing left above the reserve: the reserve must then be enough.
    @Test func exportRunsAfterAStopAtLowRates() throws {
        let f = Fake(), w = watch(f), dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var s = AppSettings(); s.autoProcess = true; s.autoZoom = true; s.exportProfile = .share; s.echoCancel = false; s.transcribe = false
        w.beginRecording(folder: dir, settings: s)
        let raw: Int64 = 3_000_000_000, rate = 1_000_000.0   // 1 MB/s, 50 min recorded
        let reserve = DiskSpace.Reserve.forExport(s).bytes(rawBytes: raw, seconds: 3000)
        f.free = reserve + Int64(30 * (rate + rate * DiskSpace.Reserve.forExport(s).perRawByte))   // under the 60 s stop
        #expect(w.roomToExport(rawBytes: raw, seconds: 3000), "the reserve was kept for this export")
        f.free = reserve - 200_000_000
        #expect(!w.roomToExport(rawBytes: raw, seconds: 3000), "less than the reserve kept back: leave it for later")
    }

    @Test func hardwareEncodingReservesMore() {
        var s = AppSettings(); s.autoProcess = true; s.autoZoom = false; s.transcribe = false
        for p in [ExportProfile.share, .web] {
            s.exportProfile = p
            s.hardwareEncode = false; let soft = DiskSpace.Reserve.forExport(s).perRawByte
            s.hardwareEncode = true; let hard = DiskSpace.Reserve.forExport(s).perRawByte
            #expect(hard > soft, "\(p)")
        }
        s.exportProfile = .archive
        s.hardwareEncode = false; let a = DiskSpace.Reserve.forExport(s).perRawByte
        s.hardwareEncode = true
        #expect(DiskSpace.Reserve.forExport(s).perRawByte == a, "Archive is always x265")
    }
}

@MainActor @Suite struct CleanupTests {
    @Test func workFiles() {
        for n in ["zoomed.mov", "mic_aec.f32", "final.partial.mp4", "final.subs.partial.mp4", "transcribe-1.wav"] { #expect(Cleanup.isTemp(n), "\(n)") }
        for n in ["raw.mov", "final.mp4", "cursor.json", "transcript.json", "transcript.en.vtt", "thumb.jpg"] { #expect(!Cleanup.isTemp(n), "\(n)") }
    }

    @Test func rawCapturesExpireOnlyWithAnExport() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-keep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let now = Date(timeIntervalSince1970: 2_000_000_000), day: TimeInterval = 86_400
        func make(_ folder: String, age days: Double, raw: Bool = true, final: Bool = true) throws -> Recording {
            let d = base.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            if raw { try Data(count: 1000).write(to: d.appendingPathComponent("raw.mov")) }
            if final { try Data(count: 1000).write(to: d.appendingPathComponent("final.mp4")) }
            var r = Recording(title: folder, folder: folder, rawFile: "raw.mov", duration: 10)
            r.base = base.path
            if final { r.processedFile = "final.mp4" }
            r.createdAt = now.addingTimeInterval(-days * day)
            return r
        }
        let old = try make("old", age: 8), justDue = try make("due", age: 7), young = try make("young", age: 6.9)
        let noExport = try make("noexport", age: 30, final: false), gone = try make("gone", age: 30, raw: false)
        let busy = try make("busy", age: 30)
        let items = [old, justDue, young, noExport, gone, busy]
        let ids = Cleanup.expiredRaws(items, days: 7, now: now, busy: { $0 == busy.id })
        #expect(Set(ids) == [old.id, justDue.id], "7 days or older, with an export, raw still here, not busy")
        #expect(Cleanup.expiredRaws(items, days: 30, now: now, busy: { _ in false }) == [busy.id])
    }

    @Test func offersAndDeletesOnlyWhatsSafe() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-clean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        func make(_ folder: String, raw: Bool, final: Bool, extra: [String] = []) throws -> Recording {
            let d = base.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            if raw { try Data(count: 300_000).write(to: d.appendingPathComponent("raw.mov")) }
            if final { try Data(count: 100_000).write(to: d.appendingPathComponent("final.mp4")) }
            for e in extra { try Data(count: 50_000).write(to: d.appendingPathComponent(e)) }
            var r = Recording(title: folder, folder: folder, rawFile: "raw.mov", duration: 10)
            r.base = base.path
            if final { r.processedFile = "final.mp4" }
            return r
        }
        var up = try make("uploaded", raw: true, final: true)
        up.status = .uploaded; up.links = ["s3": "https://example.invalid/x"]
        let exported = try make("exported", raw: true, final: true, extra: ["zoomed.mov"])
        let rawOnly = try make("rawonly", raw: true, final: false, extra: ["final.partial.mp4"])
        let o = Cleanup.offer([up, exported, rawOnly], busy: { _ in false })
        #expect(o.uploaded.map(\.title) == ["uploaded"])
        #expect(Set(o.raws.map(\.title)) == ["uploaded", "exported"], "raw-only recordings keep their raw")
        #expect(o.tempCount == 2)
        let busy = Cleanup.offer([up, exported, rawOnly], busy: { $0 == exported.id })
        #expect(busy.tempCount == 1 && !busy.raws.contains { $0.title == "exported" }, "busy recordings are left alone")
    }
}

@Suite struct HardwareEncodeTests {
    @Test func shareAndWebUseTheMediaEngineArchiveStaysX265() {
        let share = Processor.videoCodecArgs(.share, hardware: true)
        #expect(share.contains("h264_videotoolbox") && !share.contains("libx264"))
        #expect(share.contains("+faststart"))
        #expect(Processor.videoCodecArgs(.web, hardware: true).contains("h264_videotoolbox"))
        #expect(Processor.videoCodecArgs(.archive, hardware: true).contains("libx265"))
        #expect(Processor.videoCodecArgs(.share).contains("libx264"), "off by default")
    }

    @Test func exportArgsFollowTheSetting() {
        var s = AppSettings()
        s.hardwareEncode = true; s.exportProfile = .share
        let r = Recording(title: "t", folder: "f", rawFile: "raw.mov", duration: 10, hasMic: true, hasSystem: true)
        #expect(Processor.exportArgs(rec: r, s: s, output: "/tmp/o.mp4").args.contains("h264_videotoolbox"))
        s.hardwareEncode = false
        #expect(Processor.exportArgs(rec: r, s: s, output: "/tmp/o.mp4").args.contains("libx264"))
    }
}

@Suite struct DriveFullTests {
    let gb: Int64 = 1_000_000_000

    @Test func levelsForTheDriveAccount() {
        #expect(DiskSpace.cloudLevel(used: 5 * gb, limit: 15 * gb, typical: gb) == .ok)
        #expect(DiskSpace.cloudLevel(used: 13 * gb, limit: 15 * gb, typical: gb) == .low, "room for two more")
        #expect(DiskSpace.cloudLevel(used: 14_500_000_000, limit: 15 * gb, typical: gb) == .full, "a typical recording won't fit")
        #expect(DiskSpace.cloudLevel(used: 1_960 * gb, limit: 2_000 * gb, typical: gb) == .full, "98% used")
        #expect(DiskSpace.cloudLevel(used: 1_850 * gb, limit: 2_000 * gb, typical: gb) == .low, "90% used")
        #expect(DiskSpace.cloudLevel(used: 50 * gb, limit: nil, typical: gb) == .ok, "no limit")
        #expect(DiskSpace.typicalUpload([]) == 100_000_000)
        #expect(DiskSpace.typicalUpload([3 * gb, gb]) == 3 * gb)
    }

    @Test func checksRoomAndExplainsAFullDrive() {
        #expect(DriveClient.fits(need: gb, used: 14 * gb, limit: 15 * gb))
        #expect(!DriveClient.fits(need: 2 * gb, used: 14 * gb, limit: 15 * gb))
        #expect(DriveClient.fits(need: 99 * gb, used: 0, limit: nil))
        let quota = Data(#"{"error":{"code":403,"errors":[{"reason":"storageQuotaExceeded","message":"The user's Drive storage quota has been exceeded."}]}}"#.utf8)
        if case .driveFull = DriveClient.uploadError(403, quota) {} else { Issue.record("403 storageQuotaExceeded is driveFull") }
        if case .http(403, _) = DriveClient.uploadError(403, Data(#"{"error":{"errors":[{"reason":"forbidden"}]}}"#.utf8)) {} else { Issue.record("other 403s stay HTTP errors") }
        #expect(UploadError.driveFull(free: 1_200_000_000, need: 3_400_000_000).localizedDescription == "Google Drive is full: 1.2 GB free, this recording needs 3.4 GB.")
        #expect(UploadError.driveFull(free: nil, need: nil).localizedDescription == "Google Drive is full.")
    }

    @MainActor @Test func offersOnlyDriveCopiesOfRecordingsStillHere() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("macrec-drive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        func make(_ folder: String, local: Bool, links: [String: String], keys: [String: String]) throws -> Recording {
            let d = base.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            if local { try Data(count: 1000).write(to: d.appendingPathComponent("raw.mov")) }
            var r = Recording(title: folder, folder: folder, rawFile: "raw.mov", duration: 5)
            r.base = base.path; r.links = links; r.remoteKeys = keys; r.status = .uploaded
            if !local { r.localDeleted = true }
            return r
        }
        let here = try make("here", local: true, links: ["drive": "l"], keys: ["drive": "id1"])
        let onlyDrive = try make("cloudonly", local: false, links: ["drive": "l"], keys: ["drive": "id2"])
        let s3 = try make("s3", local: true, links: ["s3": "l"], keys: ["s3": "k"])
        let old = try make("noid", local: true, links: ["drive": "l"], keys: [:])
        #expect(Cleanup.canDeleteDriveCopy(here))
        #expect(!Cleanup.canDeleteDriveCopy(onlyDrive), "never the last copy")
        #expect(!Cleanup.canDeleteDriveCopy(s3) && !Cleanup.canDeleteDriveCopy(old))
        #expect(Cleanup.offer([here, onlyDrive, s3, old], busy: { _ in false }).driveCopies.map(\.title) == ["here"])
    }
}
