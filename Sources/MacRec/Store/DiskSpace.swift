import Foundation

/// How much room is left for recording, and how worried to be about it. The maths only: `DiskWatch` reads the disk
/// and acts on the levels.
enum DiskSpace {
    /// ok → low (under 15 min, or under 5 GB free) → veryLow (under 5 min) → full (under 1 min, or at the reserve:
    /// a recording stops and is saved, and a new one can't start).
    enum Level: String, Codable, Sendable, Comparable, CaseIterable {
        case ok, low, veryLow, full
        static func < (a: Level, b: Level) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
    }

    static let lowSeconds: Double = 15 * 60
    static let veryLowSeconds: Double = 5 * 60
    static let stopSeconds: Double = 60
    static let lowFreeBytes: Int64 = 5_000_000_000
    static let minimumReserve: Int64 = 1_000_000_000
    /// After a stop for space, the export runs when the reserve, less its base, is still free plus this much.
    static let exportMargin: Int64 = 100_000_000

    /// Space kept back so the recording can be finished: the moov and the files the export and the transcript write
    /// next to it. It grows with the recording, so it's a model: a base, a part of every byte recorded, and a part
    /// of every second.
    struct Reserve: Equatable, Sendable {
        var base: Int64 = 200_000_000
        var perRawByte: Double = 0
        var perSecond: Double = 0

        func bytes(rawBytes: Int64, seconds: Double) -> Int64 {
            max(DiskSpace.minimumReserve, base + Int64(Double(rawBytes) * perRawByte + seconds * perSecond))
        }

        /// What the export after this recording will need, by the settings it runs with.
        /// - The auto-zoom render is a second copy of the video at about the raw bitrate (`zoomed.mov`).
        /// - The export itself: at most about a third of the raw for Share, more for the bigger profiles (measured on
        ///   screen recordings it's far less; this errs on the safe side).
        /// - Audio work files: echo cancellation's f32 tracks (48 kHz × 4 B, up to three) and the transcript's
        ///   16 kHz wavs.
        static func forExport(_ s: AppSettings) -> Reserve {
            guard s.autoProcess || s.transcribe else { return Reserve() }
            var r = Reserve()
            if s.autoProcess {
                if s.autoZoom { r.perRawByte += 1 }
                r.perRawByte += exportShare(s)
                // Export while recording: the joined pieces (live/video.mp4) sit next to the export as it's written.
                if LivePieces.notUsed(s) == nil { r.perRawByte += exportShare(s) }
                if s.echoCancel { r.perSecond += 3 * 48_000 * 4 }
            }
            if s.transcribe { r.perSecond += 2 * 16_000 * 2 }
            return r
        }

        /// The export's size as a part of the raw, erring high. The media engine's files are several times x264's at
        /// the same quality (about 7× measured on Share), so they can come close to the raw size. Archive is x265.
        static func exportShare(_ s: AppSettings) -> Double {
            switch (s.exportProfile, s.hardwareEncode) {
            case (.share, false): return 0.35
            case (.web, false): return 0.5
            case (.share, true): return 0.7
            case (.web, true): return 1
            case (.archive, _): return 0.8
            }
        }
    }

    struct Reading: Equatable, Sendable {
        var freeBytes: Int64
        var reserveBytes: Int64
        var bytesPerSecond: Double?
        /// Recording time left before the free space reaches the reserve, at the current rate. Nil: unknown (no rate).
        var secondsLeft: Double?
        var level: Level

        var minutesLeft: Int? { secondsLeft.map { Int(($0 / 60).rounded(.down)) } }
    }

    /// The level for `free` bytes when the reserve is `reserve` and the recording writes `bytesPerSecond` (and the
    /// reserve grows by `reserveGrowth` bytes a second as it does).
    static func assess(free: Int64, reserve: Int64, bytesPerSecond: Double?, reserveGrowth: Double = 0) -> Reading {
        let usable = free - reserve
        var secondsLeft: Double?
        if let r = bytesPerSecond, r + reserveGrowth > 1_000 { secondsLeft = max(0, Double(usable) / (r + reserveGrowth)) }
        if usable <= 0 { secondsLeft = 0 }
        let level: Level
        if usable <= 0 || (secondsLeft ?? .infinity) < stopSeconds { level = .full }
        else if (secondsLeft ?? .infinity) < veryLowSeconds { level = .veryLow }
        else if (secondsLeft ?? .infinity) < lowSeconds || free < lowFreeBytes { level = .low }
        else { level = .ok }
        return Reading(freeBytes: free, reserveBytes: reserve, bytesPerSecond: bytesPerSecond, secondsLeft: secondsLeft, level: level)
    }

    /// The write rate over the last `window` seconds, from samples of how much the recording has written.
    struct RateMeter: Sendable {
        var window: Double = 30
        private(set) var samples: [(t: Double, bytes: Int64)] = []

        init(window: Double = 30) { self.window = window }

        mutating func add(t: Double, bytes: Int64) {
            samples.append((t, bytes))
            // Keep one sample older than the window, so the span covers all of it.
            while samples.count > 2, samples[1].t <= t - window { samples.removeFirst() }
        }

        /// Bytes a second; nil until there are 5 s of samples.
        var rate: Double? {
            guard let a = samples.first, let b = samples.last, b.t - a.t >= 5 else { return nil }
            return max(0, Double(b.bytes - a.bytes) / (b.t - a.t))
        }

        mutating func reset() { samples = [] }
    }

    /// The raw capture's bytes a second, for a guess before recording: the engine's video bitrate plus the audio
    /// tracks (`RecordingEngine` uses the same numbers).
    static func typicalRate(width: Int, height: Int, fps: Int, hevc: Bool, audioTracks: Int) -> Double {
        Double(RecordingEngine.videoBitrate(width: width, height: height, fps: fps, hevc: hevc) + audioTracks * 192_000) / 8
    }

    /// Free space on the volume of `url`, as macOS offers it for important files (it may purge caches for it).
    static func free(at url: URL) -> Int64? {
        try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    /// The bytes of the regular files in a folder (a recording's folder: raw.mov, and the live export's pieces).
    static func folderBytes(_ dir: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
        var n: Int64 = 0
        for case let u as URL in e {
            guard let v = try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
            n += Int64(v.totalFileAllocatedSize ?? 0)
        }
        return n
    }

    /// How full a cloud account is: full when a typical recording (`typical` bytes) no longer fits or it's 98% used,
    /// low at 90% or with room for fewer than three. No limit: ok.
    static func cloudLevel(used: Int64, limit: Int64?, typical: Int64) -> Level {
        guard let limit, limit > 0 else { return .ok }
        let free = limit - used, share = Double(used) / Double(limit)
        if free < typical || share >= 0.98 { return .full }
        if free < typical * 3 || share >= 0.9 { return .low }
        return .ok
    }

    /// The size of a typical upload: the largest of the last ten recordings, at least 100 MB.
    static func typicalUpload(_ sizes: [Int64]) -> Int64 { max(100_000_000, sizes.prefix(10).max() ?? 0) }

    /// "About 14 minutes of space left", for the HUD and the notifications.
    static func timeLeftText(_ r: Reading) -> String {
        guard let m = r.secondsLeft.map({ Int(($0 / 60).rounded()) }) else {
            return "\(ByteCountFormatter.string(fromByteCount: max(0, r.freeBytes), countStyle: .file)) free"
        }
        if m < 1 { return "Less than a minute of space left" }
        return "About \(m) minute\(m == 1 ? "" : "s") of space left"
    }
}
