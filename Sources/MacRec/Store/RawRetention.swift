import Foundation

/// "Delete raw captures after N days" (Settings › Storage). Once a recording is that old and has an export on this
/// Mac, its raw capture goes, to keep space free. Checked at launch, every hour, and when the setting changes.
/// Off unless turned on: without the raw capture a recording can't be trimmed, exported again or transcribed again.
@MainActor
final class RawRetention {
    static let shared = RawRetention()
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        apply()
        let t = Timer(timeInterval: 3600, repeats: true) { _ in MainActor.assumeIsolated { _ = RawRetention.shared.apply() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Deletes the raw captures that are due and returns the bytes freed.
    @discardableResult
    func apply(now: Date = Date()) -> Int64 {
        guard let days = SettingsStore.shared.s.deleteRawAfterDays, days > 0 else { return 0 }
        let lib = Library.shared, pipeline = Pipeline.shared
        // One at a time, each checked again by Cleanup.run: one that can't go (an export started meanwhile) doesn't
        // hold up the rest.
        var freed: Int64 = 0
        for id in Cleanup.expiredRaws(lib.items, days: days, now: now, busy: pipeline.isBusy) {
            freed += (try? Cleanup.run(deleteLocal: [], deleteRaw: [id], temp: false, lib: lib, busy: pipeline.isBusy)) ?? 0
        }
        if freed > 0 { DiskWatch.shared.checkIdle(notify: false) }
        return freed
    }
}
