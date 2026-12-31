import Foundation
import AVFoundation
import Speech
import FluidAudio
#if canImport(CTiny)
import CTiny
#endif

/// Spike (measure only): `MacRec --lang-bench [<recording>] [--mic a.wav] [--system b.wav] --models <dir>
/// [--ref meeting.ref.tsv] [--turns diar|ref] [--out dir] [--name label] [--apple-install]`
///
/// Per speaker turn (from offline diarization, as in --speaker-bench; or the reference's own turns with
/// `--turns ref`): tinylid's language among "en,hi", then the turn transcribed by tinyasr's Hindi model (hi-mr-ur) and
/// its English model (en-es-it-pt), beam 4, and by Apple's SpeechTranscriber in hi-IN and en-IN when installed (they
/// run once over the track; their words are put in the turns by time). Writes the outputs side by side to
/// `<out>/<name>-lang.md`; with `--ref` (start, end, speaker, lang, text per utterance) also WER per option for Hindi,
/// English and Hinglish utterances and how often tinylid is right.
///
/// `--models` holds tinyasr's `hi-mr-ur.tzf`, `en-es-it-pt.tzf`, `silero_vad.onnx` and `tinylid.bin` (the .gz files
/// as downloaded are unpacked next to them on first use).
enum LangBench {
    struct Ref { let start: Double, end: Double, speaker: String, lang: String, text: String }

    struct Row {
        let turn: SpikeKit.Turn
        let role: String
        var lid = "", lidP: Float = 0
        var out: [String: String] = [:]
    }

    static func readRef(_ url: URL) -> [Ref] {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return s.split(separator: "\n").compactMap { l in
            let f = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 5, let a = Double(f[0]), let b = Double(f[1]) else { return nil }
            return Ref(start: a, end: b, speaker: f[2], lang: f[3], text: f[4])
        }
    }

    /// Unpacks `<name>.gz` next to itself when only the .gz is there; returns the unpacked file.
    static func model(_ dir: URL, _ name: String) throws -> URL {
        let u = dir.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: u.path) { return u }
        let gz = dir.appendingPathComponent(name + ".gz")
        guard FileManager.default.fileExists(atPath: gz.path) else { throw NSError(domain: "spike", code: 1, userInfo: [NSLocalizedDescriptionKey: "missing \(u.path)(.gz)"]) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        p.arguments = ["-k", gz.path]
        try p.run(); p.waitUntilExit()
        return u
    }

    static func run(_ args: [String]) async {
        #if canImport(CTiny)
        let a = SpikeKit.Args(args, after: "--lang-bench", flags: ["apple-install"])
        let out = SpikeKit.outDir(a)
        guard let models = a.url("models") else { print("lang bench: --models <dir with tinyasr models> is required"); return }
        do {
            guard let input = try await SpikeKit.input(a, index: 1, work: out.appendingPathComponent("tracks")) else {
                print("lang bench: give a recording, or --mic / --system WAVs"); return
            }
            let label = a["name"] ?? input.name
            let refs = a.url("ref").map(readRef) ?? []
            let useRef = a["turns"] == "ref" && !refs.isEmpty

            // Turns.
            var rows: [Row] = []
            var audio: [String: [Float]] = [:]
            var turnInfo = ""
            if !useRef {
                let dz = OfflineDiarizerManager(config: .default)
                try await dz.prepareModels()
                for tr in input.tracks {
                    let x = try SpikeKit.samples(tr.wav); audio[tr.role] = x
                    let t0 = SpikeKit.now()
                    let res = try await dz.process(audio: x)
                    let turns = merged(res.segments.map { SpikeKit.Turn(start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds), speaker: $0.speakerId) })
                    turnInfo += "\(tr.role): \(turns.count) turns, \(Set(turns.map(\.speaker)).count) clusters, diarized in \(SpikeKit.f(SpikeKit.now() - t0)) s. "
                    rows += turns.map { Row(turn: $0, role: tr.role) }
                }
            } else {
                for tr in input.tracks { audio[tr.role] = try SpikeKit.samples(tr.wav) }
                let role = input.tracks[0].role
                rows = refs.map { Row(turn: SpikeKit.Turn(start: $0.start, end: $0.end, speaker: $0.speaker), role: role) }
                turnInfo = "\(rows.count) reference turns. "
            }
            rows.sort { ($0.role, $0.turn.start) < ($1.role, $1.turn.start) }
            print("lang bench: \(label); \(turnInfo)")

            // tinylid.
            var err = [CChar](repeating: 0, count: 512)
            let lidData = try Data(contentsOf: model(models, "tinylid.bin"))
            let vadURL = try model(models, "silero_vad.onnx")
            let vadData = try Data(contentsOf: vadURL)
            let m0 = SpikeKit.footprintMiB(), l0 = SpikeKit.now()
            let lid = lidData.withUnsafeBytes { tinylid_load($0.bindMemory(to: UInt8.self).baseAddress, lidData.count) }
            _ = vadData.withUnsafeBytes { tinylid_set_vad(lid, $0.bindMemory(to: UInt8.self).baseAddress, vadData.count) }
            tinylid_set_threads(lid, perfCores())
            var stats: [String: (load: Double, mib: Double, run: Double)] = [:]
            stats["tinylid"] = (SpikeKit.now() - l0, SpikeKit.footprintMiB() - m0, 0)
            let r0 = SpikeKit.now()
            for i in rows.indices {
                let x = SpikeKit.slice(audio[rows[i].role] ?? [], rows[i].turn.start, rows[i].turn.end)
                var lang = [CChar](repeating: 0, count: 32)
                var p: Float = 0
                let ok = x.withUnsafeBufferPointer { tinylid_detect(lid, $0.baseAddress, x.count, "en,hi", &lang, 32, &p) }
                rows[i].lid = ok == 1 ? String(cString: lang) : "none"
                rows[i].lidP = p
            }
            stats["tinylid"]!.run = SpikeKit.now() - r0
            tinylid_free(lid)

            // tinyasr, each model over every turn.
            for (key, file, code) in [("tiny-hi", "hi-mr-ur.tzf", "hi"), ("tiny-en", "en-es-it-pt.tzf", "en")] {
                let path = try model(models, file)
                let m1 = SpikeKit.footprintMiB(), t1 = SpikeKit.now()
                guard let m = tinyasr_load_file(path.path, vadURL.path, &err, err.count) else { print("\(key): \(String(cString: err))"); continue }
                tinyasr_set_threads(m, perfCores())
                let load = SpikeKit.now() - t1, mib = SpikeKit.footprintMiB() - m1
                let t2 = SpikeKit.now()
                for i in rows.indices {
                    let x = SpikeKit.slice(audio[rows[i].role] ?? [], rows[i].turn.start, rows[i].turn.end)
                    rows[i].out[key] = transcribe(m, code, x)
                }
                stats[key] = (load, mib, SpikeKit.now() - t2)
                tinyasr_free(m)
            }

            // Apple, when the language is installed (or --apple-install).
            if #available(macOS 26, *) {
                let installed = Set(await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) })
                for (key, loc) in [("apple-hi", "hi-IN"), ("apple-en", "en-IN")] {
                    if !installed.contains(loc) && !a.flags.contains("apple-install") { print("\(key): \(loc) not installed; skipped"); continue }
                    let t3 = SpikeKit.now()
                    for tr in input.tracks {
                        let words = try await appleWords(tr.wav, locale: loc)
                        for i in rows.indices where rows[i].role == tr.role {
                            let t = rows[i].turn
                            rows[i].out[key] = words.filter { let mid = ($0.1 + $0.2) / 2; return mid >= t.start && mid < t.end }.map(\.0).joined(separator: " ")
                        }
                    }
                    stats[key] = (0, .nan, SpikeKit.now() - t3)
                }
            }

            let audioSec = input.tracks.compactMap { audio[$0.role] }.reduce(0.0) { $0 + Double($1.count) / SpikeKit.sampleRate }
            let speechSec = rows.reduce(0.0) { $0 + $1.turn.duration }
            print(String(format: "\n%.0f s of audio, %.0f s in turns", audioSec, speechSec))
            for (k, s) in stats.sorted(by: { $0.key < $1.key }) {
                print("  \(k): load \(SpikeKit.f(s.load)) s, +\(SpikeKit.f(s.mib, 0)) MiB; run \(SpikeKit.f(s.run, 1)) s (RTF \(SpikeKit.f(s.run / max(speechSec, 1e-9), 4)) of speech)")
            }
            print("  peak RAM \(SpikeKit.f(SpikeKit.peakMiB(), 0)) MiB")
            print("  tinyasr gives no per-word or per-turn score: its file results are only text, start, end (and join).")

            // Side by side.
            let keys = ["tiny-hi", "tiny-en", "apple-hi", "apple-en"].filter { k in rows.contains { $0.out[k] != nil } }
            var md = "# \(label): languages per turn\n\n\(turnInfo)Options: \(keys.joined(separator: ", ")). Detected: tinylid among en, hi.\n\n"
            md += "| time | speaker | detected | " + keys.joined(separator: " | ") + (refs.isEmpty ? "" : " | reference (lang) ") + "|\n"
            md += "|---|---|---|" + keys.map { _ in "---|" }.joined() + (refs.isEmpty ? "" : "---|") + "\n"
            for r in rows {
                let ref = refs.isEmpty ? "" : bestRef(r.turn, refs).map { " | \(SpikeKit.cell($0.text)) (\($0.lang))" } ?? " | "
                md += "| \(SpikeKit.f(r.turn.start, 1))–\(SpikeKit.f(r.turn.end, 1)) | \(r.role) \(r.turn.speaker) | \(r.lid) \(SpikeKit.f(Double(r.lidP), 2)) | "
                md += keys.map { SpikeKit.cell(r.out[$0] ?? "") }.joined(separator: " | ") + ref + " |\n"
            }

            // Scores.
            var report: [String: Any] = ["name": label, "turns": useRef ? "ref" : "diar", "rows": rows.count,
                                         "stats": stats.mapValues { ["load": $0.load, "mib": $0.mib, "run": $0.run, "rtf": $0.run / max(speechSec, 1e-9)] }]
            if !refs.isEmpty {
                let s = score(rows, refs, keys: keys + ["auto"])
                md += "\n## Scores\n\n" + s.text
                print("\n" + s.text)
                report["scores"] = s.json
            }
            SpikeKit.write(md, to: out.appendingPathComponent("\(label)-lang.md"))
            SpikeKit.writeJSON(report, to: out.appendingPathComponent("\(label)-lang\(useRef ? "-ref" : "").json"))
        } catch {
            print("lang bench failed: \(error)")
        }
        #else
        print("lang bench: tinyasr isn't built; run scripts/vendor-tiny.sh, then swift build")
        #endif
    }

    /// Consecutive segments of the same cluster with a gap under 0.5 s become one turn.
    static func merged(_ ts: [SpikeKit.Turn]) -> [SpikeKit.Turn] {
        var out: [SpikeKit.Turn] = []
        for t in ts.sorted(by: { $0.start < $1.start }) {
            if let l = out.last, l.speaker == t.speaker, t.start - l.end < 0.5 { out[out.count - 1].end = max(l.end, t.end) } else { out.append(t) }
        }
        return out.filter { $0.duration >= 0.3 }
    }

    static func bestRef(_ t: SpikeKit.Turn, _ refs: [Ref]) -> Ref? {
        refs.max { SpikeKit.overlap(t, .init(start: $0.start, end: $0.end, speaker: "")) < SpikeKit.overlap(t, .init(start: $1.start, end: $1.end, speaker: "")) }
            .flatMap { SpikeKit.overlap(t, .init(start: $0.start, end: $0.end, speaker: "")) > 0 ? $0 : nil }
    }

    /// WER per option and kind of utterance (corpus level: errors / reference words), and tinylid's accuracy. Each
    /// turn's text goes to the reference utterance it overlaps most; "auto" takes the model tinylid picked.
    static func score(_ rows: [Row], _ refs: [Ref], keys: [String]) -> (text: String, json: [String: Any]) {
        var hyp: [Int: [String: [String]]] = [:]
        var lidRight: [String: (Int, Int)] = [:], lidHinglish: [String: Int] = [:]
        for r in rows {
            guard let ref = bestRef(r.turn, refs), let i = refs.firstIndex(where: { $0.start == ref.start && $0.speaker == ref.speaker }) else { continue }
            for k in keys {
                let text = k == "auto" ? (r.lid == "hi" ? r.out["tiny-hi"] : r.out["tiny-en"]) ?? "" : r.out[k] ?? ""
                hyp[i, default: [:]][k, default: []].append(text)
            }
            if ref.lang == "hinglish" { lidHinglish[r.lid, default: 0] += 1 }
            else { var c = lidRight[ref.lang] ?? (0, 0); c.1 += 1; if r.lid == ref.lang { c.0 += 1 }; lidRight[ref.lang] = c }
        }
        var text = "WER (%; lower is better), per kind of utterance. Hinglish references mix Devanagari and Latin script.\n\n| option | " + ["hi", "en", "hinglish"].joined(separator: " | ") + " |\n|---|---|---|---|\n"
        var json: [String: Any] = [:]
        for k in keys {
            var cells: [String] = []
            for lang in ["hi", "en", "hinglish"] {
                var e = 0, n = 0
                for (i, ref) in refs.enumerated() where ref.lang == lang {
                    let h = hyp[i]?[k]?.joined(separator: " ") ?? ""
                    let w = SpikeKit.wordErrors(ref: SpikeKit.words(ref.text), hyp: SpikeKit.words(h))
                    e += w.errors; n += w.words
                }
                let wer = n > 0 ? 100 * Double(e) / Double(n) : .nan
                cells.append(SpikeKit.f(wer, 1)); json["\(k).\(lang)"] = wer
            }
            text += "| \(k) | " + cells.joined(separator: " | ") + " |\n"
        }
        // The same, script-independent: consonant skeletons after transliteration to Latin (Apple's hi-IN writes
        // Hindi in Latin letters; the references are Devanagari).
        text += "\nScript-independent CER (%): both sides transliterated to Latin, accents and vowels dropped.\n\n| option | " + ["hi", "en", "hinglish"].joined(separator: " | ") + " |\n|---|---|---|---|\n"
        for k in keys {
            var cells: [String] = []
            for lang in ["hi", "en", "hinglish"] {
                var e = 0, n = 0
                for (i, ref) in refs.enumerated() where ref.lang == lang {
                    let h = hyp[i]?[k]?.joined(separator: " ") ?? ""
                    let c = SpikeKit.charErrors(ref: SpikeKit.skeleton(ref.text), hyp: SpikeKit.skeleton(h))
                    e += c.errors; n += c.chars
                }
                let cer = n > 0 ? 100 * Double(e) / Double(n) : .nan
                cells.append(SpikeKit.f(cer, 1)); json["\(k).\(lang).cer"] = cer
            }
            text += "| \(k) | " + cells.joined(separator: " | ") + " |\n"
        }
        text += "\ntinylid (en, hi): "
        for (lang, c) in lidRight.sorted(by: { $0.key < $1.key }) {
            text += "\(lang) right \(c.0)/\(c.1) (\(SpikeKit.f(100 * Double(c.0) / Double(max(c.1, 1)), 0))%); "
            json["lid.\(lang)"] = Double(c.0) / Double(max(c.1, 1))
        }
        text += "Hinglish turns detected as " + lidHinglish.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + ".\n"
        json["lid.hinglish"] = lidHinglish
        return (text, json)
    }

    static func perfCores() -> UInt32 {
        var n: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.perflevel0.physicalcpu", &n, &size, nil, 0) == 0 && n > 0 ? UInt32(n) : 4
    }

    #if canImport(CTiny)
    /// One turn through a tinyasr file recognizer (beam 4): the words joined into text.
    static func transcribe(_ m: OpaquePointer, _ lang: String, _ x: [Float]) -> String {
        var err = [CChar](repeating: 0, count: 256)
        guard let f = tinyasr_file_new(m, lang, 4, &err, err.count) else { return "<\(String(cString: err))>" }
        defer { tinyasr_file_free(f) }
        var text = ""
        func drain() {
            while let p = tinyasr_file_next(f) {
                guard let d = String(cString: p).data(using: .utf8),
                      let ws = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { continue }
                for w in ws {
                    let t = w["text"] as? String ?? ""
                    text += ((w["join"] as? Bool) == true || text.isEmpty ? "" : " ") + t
                }
            }
        }
        x.withUnsafeBufferPointer { tinyasr_file_push(f, $0.baseAddress, x.count) }
        drain()
        tinyasr_file_finish(f)
        drain()
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #endif

    /// Apple's SpeechTranscriber over a whole file: (word, start, end).
    @available(macOS 26, *)
    static func appleWords(_ file: URL, locale: String) async throws -> [(String, Double, Double)] {
        let t = SpeechTranscriber(locale: Locale(identifier: locale), transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await req.downloadAndInstall() }
        let reader = Task { () -> [(String, Double, Double)] in
            var out: [(String, Double, Double)] = []
            for try await r in t.results {
                for run in r.text.runs {
                    let w = String(r.text[run.range].characters).trimmingCharacters(in: .whitespaces)
                    if let tr = run.audioTimeRange, !w.isEmpty { out.append((w, tr.start.seconds, tr.end.seconds)) }
                }
            }
            return out
        }
        let analyzer = SpeechAnalyzer(modules: [t])
        let audio = try AVAudioFile(forReading: file)
        if let last = try await analyzer.analyzeSequence(from: audio) { try await analyzer.finalizeAndFinish(through: last) } else { await analyzer.cancelAndFinishNow() }
        return try await reader.value
    }
}
