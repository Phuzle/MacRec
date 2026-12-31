import Foundation
import Translation
#if canImport(CTiny)
import CTiny
#endif

/// Spike (measure only): `MacRec --translate-bench [<recording>] [--lines lines.tsv] --pair hi-en|en-hi
/// [--models <tinytranslate dir>] [--out dir] [--name label] [--limit N] [--engines apple,tiny-beam4,...] [--every S --for S]`
///
/// `--every S --for S`: paced like live captions, one line every S seconds (cycling through the lines) for S seconds,
/// e.g. while `--caption-bench` runs on the same audio in another process.
///
/// Apple's session only works headless when the binary is stamped as built with the macOS 26 SDK or later
/// (LC_BUILD_VERSION sdk); SwiftPM stamps this package's binary with its deployment target (15.0), and then
/// the installed languages read as "supported" and translate fails with notInstalled.
///
/// Translates settled lines, one at a time as live captions would: a recording's transcript.json segments, or a
/// TSV of `id, source, reference` (reference may be empty). Engines:
/// - Apple's Translation framework, on device: `TranslationSession(installedSource:target:)` (macOS 26), which needs
///   no SwiftUI view but only works when both languages are already installed; with the default strategy and, on
///   macOS 26.4+, `.lowLatency`.
/// - tinytranslate (core + <src> + <src>_in + <tgt> + <tgt>_out packs in `--models`; .gz unpacked on first use), beam 4
///   and greedy.
/// Prints per engine: model load, ms per line (median, p95), CPU of this process, RAM; chrF against the references.
/// Writes the translations side by side to `<out>/<name>-translate.md`.
enum TranslateBench {
    struct Line { let id: String, source: String, reference: String }

    struct Result {
        var load = 0.0, mib = 0.0, cpu = 0.0, wall = 0.0
        var ms: [Double] = []
        var out: [String] = []
        var note = ""
    }

    static func run(_ args: [String]) async {
        let a = SpikeKit.Args(args, after: "--translate-bench")
        let out = SpikeKit.outDir(a)
        let pair = (a["pair"] ?? "hi-en").split(separator: "-").map(String.init)
        guard pair.count == 2 else { print("translate bench: --pair hi-en or en-hi"); return }
        let (src, tgt) = (pair[0], pair[1])
        var lines: [Line] = []
        var label = a["name"] ?? "lines"
        if let u = a.url("lines"), let s = try? String(contentsOf: u, encoding: .utf8) {
            lines = s.split(separator: "\n").map { l in
                let f = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                return Line(id: f[0], source: f.count > 1 ? f[1] : "", reference: f.count > 2 ? f[2] : "")
            }.filter { !$0.source.isEmpty }
            if a["name"] == nil { label = u.deletingPathExtension().lastPathComponent }
        } else if let p = a.positional.first {
            var dir = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
            if dir.pathExtension == "mov" { dir.deleteLastPathComponent() }
            guard let d = try? Data(contentsOf: dir.appendingPathComponent("transcript.json")),
                  let t = try? TranscriptStore.decoder.decode(Transcript.self, from: d) else { print("translate bench: no transcript.json in \(dir.path)"); return }
            lines = t.segments.map { Line(id: "\($0.speaker.rawValue) \(SpikeKit.f($0.start, 1))", source: $0.text, reference: "") }
            if a["name"] == nil { label = dir.lastPathComponent }
        }
        if let n = a["limit"].flatMap(Int.init) { lines = Array(lines.prefix(n)) }
        guard !lines.isEmpty else { print("translate bench: no lines (give --lines <tsv> or a recording with a transcript)"); return }
        print("translate bench: \(label), \(lines.count) lines, \(src) → \(tgt)")

        let engines = a["engines"].map { Set($0.split(separator: ",").map(String.init)) }
        func on(_ k: String) -> Bool { engines?.contains(k) ?? true }
        pace = (a.double("every", 0), a.double("for", 0))
        var results: [(String, Result)] = []
        if #available(macOS 26, *) {
            if on("apple") { results.append(("apple", await apple(lines, src, tgt, lowLatency: false))) }
            if #available(macOS 26.4, *), on("apple-lowlatency") { results.append(("apple-lowlatency", await apple(lines, src, tgt, lowLatency: true))) }
        } else {
            results.append(("apple", Result(note: "needs macOS 26 for a session without a SwiftUI view")))
        }
        #if canImport(CTiny)
        if let m = a.url("models") {
            for beam: UInt32 in [4, 1] where on("tiny-beam\(beam)") { results.append(("tiny-beam\(beam)", await tiny(lines, src, tgt, models: m, beam: beam))) }
        } else { print("tinytranslate: --models <dir> not given; skipped") }
        #else
        print("tinytranslate: not built; run scripts/vendor-tiny.sh, then swift build")
        #endif

        var report: [String: Any] = ["name": label, "pair": "\(src)-\(tgt)", "lines": lines.count]
        let hasRef = lines.contains { !$0.reference.isEmpty }
        print("")
        for (k, r) in results {
            var st: [[Int]] = []
            if hasRef { for (l, o) in zip(lines, r.out) where !l.reference.isEmpty { st = SpikeKit.addStats(st, SpikeKit.chrFStats(hyp: o, ref: l.reference)) } }
            let chrf = hasRef && !r.out.isEmpty ? SpikeKit.chrF(st) : .nan
            print("\(k): \(r.note.isEmpty ? "" : r.note + "; ")load \(SpikeKit.f(r.load)) s, +\(SpikeKit.f(r.mib, 0)) MiB; per line median \(SpikeKit.f(SpikeKit.percentile(r.ms, 0.5), 0)) ms, p95 \(SpikeKit.f(SpikeKit.percentile(r.ms, 0.95), 0)) ms; this process \(SpikeKit.f(100 * r.cpu / max(r.wall, 1e-9), 0))% of one core\(hasRef ? "; chrF \(SpikeKit.f(chrf, 1))" : "")")
            report[k] = ["load": r.load, "mib": r.mib, "msMedian": SpikeKit.percentile(r.ms, 0.5), "msP95": SpikeKit.percentile(r.ms, 0.95),
                         "cpuPercent": 100 * r.cpu / max(r.wall, 1e-9), "chrF": chrf, "note": r.note, "count": r.out.count]
        }
        print("peak RAM \(SpikeKit.f(SpikeKit.peakMiB(), 0)) MiB (Apple's translation runs in a system process: not counted here)")

        let used = results.filter { !$0.1.out.isEmpty }
        var md = "# \(label): \(src) → \(tgt)\n\n| id | source |" + (hasRef ? " reference |" : "") + used.map { " \($0.0) |" }.joined() + "\n"
        md += "|---|---|" + (hasRef ? "---|" : "") + used.map { _ in "---|" }.joined() + "\n"
        for (i, l) in lines.enumerated() {
            md += "| \(l.id) | \(SpikeKit.cell(l.source)) |" + (hasRef ? " \(SpikeKit.cell(l.reference)) |" : "")
            md += used.map { " \(SpikeKit.cell(i < $0.1.out.count ? $0.1.out[i] : "")) |" }.joined() + "\n"
        }
        SpikeKit.write(md, to: out.appendingPathComponent("\(label)-translate.md"))
        SpikeKit.writeJSON(report, to: out.appendingPathComponent("\(label)-translate.json"))
    }

    @available(macOS 26, *)
    static func apple(_ lines: [Line], _ src: String, _ tgt: String, lowLatency: Bool) async -> Result {
        var r = Result()
        let s = Locale.Language(identifier: src), t = Locale.Language(identifier: tgt)
        let status = await LanguageAvailability().status(from: s, to: t)
        // Status can read "supported" in a process where the installed model still works: try it either way.
        if status != .installed { r.note = "availability says \(status)" }
        let m0 = SpikeKit.footprintMiB(), l0 = SpikeKit.now()
        let session: TranslationSession
        if #available(macOS 26.4, *), lowLatency { session = TranslationSession(installedSource: s, target: t, preferredStrategy: .lowLatency) }
        else { session = TranslationSession(installedSource: s, target: t) }
        do {
            _ = try await session.translate(lines[0].source)   // the first call loads the model
            r.load = SpikeKit.now() - l0
            r.mib = SpikeKit.footprintMiB() - m0
            let c0 = SpikeKit.cpuSeconds(), w0 = SpikeKit.now()
            try await paced(lines) { l in
                let t0 = SpikeKit.now()
                let resp = try await session.translate(l.source)
                r.ms.append((SpikeKit.now() - t0) * 1000)
                r.out.append(resp.targetText)
            }
            r.cpu = SpikeKit.cpuSeconds() - c0; r.wall = SpikeKit.now() - w0
        } catch { r.note = "failed: \(error.localizedDescription)" }
        return r
    }

    nonisolated(unsafe) static var pace = (every: 0.0, duration: 0.0)

    /// Every line once, back to back; or, with `--every`/`--for`, one line every so often, cycling, for that long.
    static func paced(_ lines: [Line], _ body: (Line) async throws -> Void) async throws {
        guard pace.every > 0, pace.duration > 0 else { for l in lines { try await body(l) }; return }
        let start = SpikeKit.now()
        var i = 0
        while SpikeKit.now() - start < pace.duration {
            let due = start + Double(i) * pace.every
            if due > SpikeKit.now() { try await Task.sleep(nanoseconds: UInt64((due - SpikeKit.now()) * 1e9)) }
            try await body(lines[i % lines.count])
            i += 1
        }
    }

    #if canImport(CTiny)
    static func tiny(_ lines: [Line], _ src: String, _ tgt: String, models dir: URL, beam: UInt32) async -> Result {
        var r = Result()
        var err = [CChar](repeating: 0, count: 512)
        do {
            let p = { (n: String) throws -> String in try LangBench.model(dir, "\(n).ttpack").path }
            let m0 = SpikeKit.footprintMiB(), l0 = SpikeKit.now()
            guard let core = tinytranslate_core_load_file(try p("core"), &err, err.count) else { r.note = String(cString: err); return r }
            defer { tinytranslate_core_free(core) }
            guard let tr = tinytranslate_load_file(core, try p(src), try p("\(src)_in"), try p(tgt), try p("\(tgt)_out"), &err, err.count) else {
                r.note = String(cString: err); return r
            }
            defer { tinytranslate_free(tr) }
            tinytranslate_set_threads(tr, LangBench.perfCores())
            r.load = SpikeKit.now() - l0
            r.mib = SpikeKit.footprintMiB() - m0
            let c0 = SpikeKit.cpuSeconds(), w0 = SpikeKit.now()
            try await paced(lines) { l in
                let t0 = SpikeKit.now()
                var n = 0
                let o = tinytranslate_translate(tr, l.source, 0, 0, beam, 0, &n)
                r.ms.append((SpikeKit.now() - t0) * 1000)
                r.out.append(o.map { String(cString: $0) } ?? "")
                tinytranslate_string_free(o)
            }
            r.cpu = SpikeKit.cpuSeconds() - c0; r.wall = SpikeKit.now() - w0
        } catch { r.note = "\(error.localizedDescription)" }
        return r
    }
    #endif
}
