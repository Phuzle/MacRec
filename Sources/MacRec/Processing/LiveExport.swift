import Foundation
import IOKit.ps

/// Whether the Mac has room for a piece of the live export now. The recording always comes first: any one of these
/// makes the worker wait and look again in 10 s.
struct ResourceGate {
    struct Readings: Equatable, Sendable {
        var droppedRecently = false          // the writer dropped frames in the last 10 s
        var cpuBusy: Double?                 // 0...1 across all cores, measured while no piece ran; nil: unknown
        var thermal: ProcessInfo.ThermalState = .nominal
        var memoryPressure = false           // a warning or critical memory-pressure event in the last 30 s
        var lowPowerMode = false
        var onBattery = false
        var disk: DiskSpace.Level = .ok
    }

    static let cpuLimit = 0.6

    /// Why to wait, in words for the HUD ("Mac busy" and the like), or nil to go ahead.
    static func wait(_ r: Readings, onlyOnPower: Bool) -> String? {
        if r.droppedRecently { return "the recording dropped frames" }
        if r.thermal == .serious || r.thermal == .critical { return "the Mac is hot" }
        if r.memoryPressure { return "memory is low" }
        if r.lowPowerMode { return "Low Power Mode is on" }
        if onlyOnPower && r.onBattery { return "on battery" }
        if r.disk >= .low { return "disk space is low" }
        if let c = r.cpuBusy, c > cpuLimit { return "the Mac is busy" }
        return nil
    }
}

/// Reads the gate's inputs from the system.
final class SystemReadings: @unchecked Sendable {
    private var lastTicks: [UInt64]?
    private var lastAt = Date.distantPast
    /// A CPU reading over less than this is noise (a piece that ended just before a tick): wait for a longer one.
    static let minCPUWindow: TimeInterval = 2
    private var pressureAt = Date.distantPast
    private var source: DispatchSourceMemoryPressure?
    private let lock = NSLock()

    init() {
        let s = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        s.setEventHandler { [weak self] in self?.lock.withLock { self?.pressureAt = Date() } }
        s.resume()
        source = s
    }

    deinit { source?.cancel() }

    var memoryPressure: Bool { lock.withLock { Date().timeIntervalSince(pressureAt) < 30 } }

    /// Seconds since the CPU baseline.
    var cpuWindow: TimeInterval { Date().timeIntervalSince(lastAt) }

    /// Busy share of all cores since the last call (nil the first time).
    func cpuBusy() -> Double? {
        guard let ticks = cpuTicks() else { return nil }
        defer { lastTicks = ticks; lastAt = Date() }
        guard let last = lastTicks, ticks[1] > last[1] else { return nil }
        return Double(ticks[0] &- last[0]) / Double(ticks[1] - last[1])
    }

    /// Busy and total ticks over all cores since boot.
    private func cpuTicks() -> [UInt64]? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        // Per core: user, system, idle, nice.
        var ticks: [UInt64] = [0, 0]   // busy, total
        for c in 0..<Int(count) {
            let base = c * Int(CPU_STATE_MAX)
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let sys = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            ticks[0] += user + sys + nice
            ticks[1] += user + sys + nice + idle
        }
        return ticks
    }

    /// Resets the CPU baseline (after a piece ran, its own load mustn't count).
    func resetCPU() { _ = cpuBusy() }

    static var onBattery: Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }
}

/// The worker that runs while recording (see `LivePieces`). The recorder calls `tick` every 10 s with how much the
/// raw file holds; the worker encodes the next piece when the gate allows, one at a time.
@MainActor
final class LiveExport: ObservableObject {
    static let shared = LiveExport()

    enum Status: Equatable {
        case off(String)          // not used for this recording, and why
        case working              // encoding a piece
        case waiting(String)      // the gate said wait, and why
        case upToDate             // nothing to do until the next 10 s
    }

    @Published private(set) var status: Status = .off("Not recording")
    /// Seconds of the recording already exported.
    @Published private(set) var doneSeconds: Double = 0

    var readings = SystemReadings()
    private var recording: URL?
    private var raw: URL?
    private var settings = AppSettings()
    private var manifest: LivePieces.Manifest?
    private var job: Task<Void, Never>?
    private var jobID = 0
    private var lastDropped = 0
    private var droppedAtStart = 0

    func begin(folder: URL, raw: URL, settings s: AppSettings) {
        end(closed: false)
        if let why = LivePieces.notUsed(s) { status = .off(why); return }
        guard FFmpeg.path != nil else { status = .off("ffmpeg isn't installed"); return }
        recording = folder; self.raw = raw; settings = s
        LivePieces.remove(folder)
        let m = LivePieces.Manifest(key: LivePieces.key(s), fps: s.fps)
        manifest = m
        try? LivePieces.save(m, folder)
        doneSeconds = 0; lastDropped = 0
        readings.resetCPU()
        status = .upToDate
    }

    /// Called every 10 s while recording.
    func tick(written: Double, dropped: Int) {
        guard let folder = recording, let raw, var m = manifest else { return }
        let droppedNow = dropped - lastDropped
        lastDropped = dropped
        if job != nil {
            // The recording is struggling: stop this piece and try it again later.
            if droppedNow > 0 { job?.cancel(); job = nil; status = .waiting("the recording dropped frames"); readings.resetCPU() }
            return
        }
        // A piece ended moments ago: the CPU since then says nothing yet. Look again at the next tick.
        if readings.cpuWindow < SystemReadings.minCPUWindow, droppedNow == 0 { return }
        let r = ResourceGate.Readings(droppedRecently: droppedNow > 0, cpuBusy: readings.cpuBusy(),
                                      thermal: ProcessInfo.processInfo.thermalState, memoryPressure: readings.memoryPressure,
                                      lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                      onBattery: settings.liveExportOnlyOnPower && SystemReadings.onBattery,
                                      disk: DiskWatch.shared.reading?.level ?? .ok)
        if let why = ResourceGate.wait(r, onlyOnPower: settings.liveExportOnlyOnPower) { status = .waiting(why); return }
        guard let range = LivePieces.nextRange(doneUntil: m.doneUntil, available: written - LivePieces.behind) else {
            status = .upToDate; return
        }
        status = .working
        let s = settings, index = m.pieces.count + 1
        jobID += 1
        let id = jobID
        job = Task { [weak self] in
            defer { if let self, self.jobID == id { self.job = nil; self.readings.resetCPU() } }
            do {
                let piece = try await LivePieces.encode(raw: raw, recording: folder, index: index, start: range.start,
                                                        end: range.end, s: s, gentle: true)
                guard let self, self.recording == folder else { return }
                m.pieces.append(piece)
                self.manifest = m
                try? LivePieces.save(m, folder)
                self.doneSeconds = m.doneUntil
                self.status = .upToDate
            } catch {
                guard let self, self.recording == folder else { return }
                if !(error is CancellationError) { self.status = .waiting("a piece didn't work; trying again") }
            }
        }
    }

    /// The recording stopped (`closed`: normally) or was abandoned. A piece in progress is stopped; the export
    /// after the recording encodes the rest.
    func end(closed: Bool) {
        job?.cancel(); job = nil
        if closed, let folder = recording, var m = manifest {
            m.closed = true
            try? LivePieces.save(m, folder)
        } else if let folder = recording, !closed {
            LivePieces.remove(folder)
        }
        recording = nil; raw = nil; manifest = nil
        status = .off("Not recording")
    }

    /// Words for the HUD and the web UI, or nil when there's nothing to say.
    var statusText: String? {
        switch status {
        case .off: return nil
        case .working, .upToDate: return "Exporting as you go"
        case .waiting(let why): return "Export waiting (\(why))"
        }
    }
}
