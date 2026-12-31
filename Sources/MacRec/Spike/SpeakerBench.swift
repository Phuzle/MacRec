import Foundation
import FluidAudio

/// Spike (measure only): `MacRec --speaker-bench [<recording> [<recording2>]] [--mic a.wav] [--system b.wav]
/// [--mic2 c.wav] [--system2 d.wav] [--mic-rttm ...] [--out dir] [--name label] [--no-live] [--lseend dihard3|callhome|ami|dihard2]`
///
/// 1. Offline diarization (pyannote community-1 + clustering, FluidAudio's `OfflineDiarizerManager`) on each track
///    on its own: turns per cluster, clusters per track, wall time, real-time factor, peak RAM; DER when labels are given.
/// 2. One fingerprint per cluster: the mean WeSpeaker embedding of its clean turns (no other cluster talking) > 2 s.
///    Cosine distance between every pair of clusters, in one recording and across the two.
/// 3. FluidAudio's `SpeakerManager`: recording 1's clusters as known speakers, recording 2's matched against them at
///    0.5, 0.6, 0.65 (default) and 0.7.
/// 4. Echo: a mic cluster that talks while a system cluster talks, with a small distance, is the call leaking into the mic.
/// 5. Live: LS-EEND on the system track in 100 ms chunks; its delay, and how well it agrees with the offline result.
enum SpeakerBench {
    struct Cluster {
        let key: String           // "<recording>/<role>/<id>"
        let rec: Int
        let role: String
        let id: String
        var turns: [SpikeKit.Turn]
        var fingerprint: [Float] = []
        var cleanSeconds = 0.0
        var fromFallback = false
        var truth: String?        // the labelled speaker it overlaps most, when labels are given
        var speech: Double { turns.reduce(0) { $0 + $1.duration } }
    }

    static let thresholds: [Float] = [0.5, 0.6, 0.65, 0.7]

    static func run(_ args: [String]) async {
        let a = SpikeKit.Args(args, after: "--speaker-bench", flags: ["no-live", "no-embed"])
        let out = SpikeKit.outDir(a)
        do {
            var inputs: [SpikeKit.Input] = []
            for n in 1...2 { if let i = try await SpikeKit.input(a, index: n, work: out.appendingPathComponent("tracks")) { inputs.append(i) } }
            guard !inputs.isEmpty else { print("speaker bench: give a recording, or --mic / --system WAVs"); return }
            let label = a["name"] ?? inputs.map(\.name).joined(separator: "+")
            var report: [String: Any] = ["name": label]

            let t0 = SpikeKit.now(), m0 = SpikeKit.footprintMiB()
            let dz = OfflineDiarizerManager(config: .default)
            try await dz.prepareModels()
            let load = SpikeKit.now() - t0
            print("speaker bench: \(label); diarizer models ready in \(SpikeKit.f(load)) s, +\(SpikeKit.f(SpikeKit.footprintMiB() - m0, 0)) MiB")
            report["modelLoadSeconds"] = load

            var clusters: [Cluster] = []
            var tracksOut: [[String: Any]] = []
            var audio: [String: [Float]] = [:]
            for (ri, input) in inputs.enumerated() {
                for tr in input.tracks {
                    let x = try SpikeKit.samples(tr.wav)
                    audio["\(ri)/\(tr.role)"] = x
                    let dur = Double(x.count) / SpikeKit.sampleRate
                    let s0 = SpikeKit.now(), c0 = SpikeKit.cpuSeconds()
                    let res = try await dz.process(audio: x)
                    let wall = SpikeKit.now() - s0, cpu = SpikeKit.cpuSeconds() - c0
                    let turns = res.segments.map { SpikeKit.Turn(start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds), speaker: $0.speakerId) }
                    var byID: [String: [SpikeKit.Turn]] = [:]
                    for t in turns { byID[t.speaker, default: []].append(t) }
                    let ref = tr.rttm.map(SpikeKit.readRTTM) ?? []
                    print("\n[\(input.name) \(tr.role)] \(SpikeKit.f(dur, 0)) s: \(byID.count) cluster(s)\(ref.isEmpty ? "" : ", \(Set(ref.map(\.speaker)).count) labelled"); wall \(SpikeKit.f(wall)) s, RTF \(SpikeKit.f(wall / dur, 4)), CPU \(SpikeKit.f(cpu)) s, peak RAM \(SpikeKit.f(SpikeKit.peakMiB(), 0)) MiB")
                    var row: [String: Any] = ["recording": input.name, "role": tr.role, "seconds": dur, "clusters": byID.count,
                                              "wall": wall, "rtf": wall / dur, "cpu": cpu, "peakMiB": SpikeKit.peakMiB()]
                    for (id, ts) in byID.sorted(by: { $0.key < $1.key }) {
                        var c = Cluster(key: "\(ri + 1)/\(tr.role)/\(id)", rec: ri, role: tr.role, id: id, turns: ts.sorted { $0.start < $1.start })
                        if !ref.isEmpty {
                            var best: (String, Double) = ("", 0)
                            for spk in Set(ref.map(\.speaker)) {
                                let o = SpikeKit.coActive(c.turns, ref.filter { $0.speaker == spk })
                                if o > best.1 { best = (spk, o) }
                            }
                            c.truth = best.1 > 0.3 * c.speech ? best.0 : "none"
                        }
                        let list = c.turns.prefix(12).map { "\(SpikeKit.f($0.start, 1))-\(SpikeKit.f($0.end, 1))" }.joined(separator: " ")
                        print("  \(c.key): \(c.turns.count) turns, \(SpikeKit.f(c.speech, 1)) s\(c.truth.map { " (mostly \($0))" } ?? ""): \(list)\(c.turns.count > 12 ? " …" : "")")
                        clusters.append(c)
                    }
                    if !ref.isEmpty {
                        let hyp = turns.map { DERSpeakerSegment(speaker: $0.speaker, start: $0.start, end: $0.end) }
                        let r = ref.map { DERSpeakerSegment(speaker: $0.speaker, start: $0.start, end: $0.end) }
                        let d0 = DiarizationDER.compute(ref: r, hyp: hyp), d25 = DiarizationDER.compute(ref: r, hyp: hyp, collar: 0.25)
                        print("  DER \(SpikeKit.f(100 * d0.der, 1))% (miss \(SpikeKit.f(100 * d0.miss / max(d0.totalRefSpeech, 1e-9), 1)), false alarm \(SpikeKit.f(100 * d0.falseAlarm / max(d0.totalRefSpeech, 1e-9), 1)), confusion \(SpikeKit.f(100 * d0.confusion / max(d0.totalRefSpeech, 1e-9), 1))); with 0.25 s collar \(SpikeKit.f(100 * d25.der, 1))%")
                        row["der"] = d0.der; row["der_collar"] = d25.der; row["labelled"] = Set(ref.map(\.speaker)).count
                        row["miss"] = d0.miss / max(d0.totalRefSpeech, 1e-9); row["falseAlarm"] = d0.falseAlarm / max(d0.totalRefSpeech, 1e-9)
                        row["confusion"] = d0.confusion / max(d0.totalRefSpeech, 1e-9)
                    }
                    tracksOut.append(row)
                }
            }
            report["tracks"] = tracksOut

            // Fingerprints: mean embedding of clean turns > 2 s.
            guard !a.flags.contains("no-embed") else { finish(report, out, label); return }
            let e0 = SpikeKit.now()
            for i in clusters.indices {
                let c = clusters[i]
                let others = clusters.filter { $0.rec == c.rec && $0.role == c.role && $0.id != c.id }.flatMap(\.turns)
                let clean = c.turns.filter { t in t.duration > 2 && !others.contains { SpikeKit.overlap($0, t) > 0 } }
                var spans = clean.map { $0.start..<$0.end }
                if spans.isEmpty {   // no clean turn: fall back to its longest turns
                    spans = c.turns.sorted { $0.duration > $1.duration }.prefix(3).filter { $0.duration > 0.5 }.map { $0.start..<$0.end }
                    clusters[i].fromFallback = true
                }
                guard !spans.isEmpty, let x = audio["\(c.rec)/\(c.role)"] else { continue }
                let embs = try await dz.embedSpans(audioSource: ArrayAudioSampleSource(samples: x), spans: spans)
                clusters[i].fingerprint = mean(embs.map(normalize))
                clusters[i].cleanSeconds = clean.reduce(0) { $0 + $1.duration }
            }
            print("\nfingerprints: \(clusters.count) clusters in \(SpikeKit.f(SpikeKit.now() - e0)) s (clean turns > 2 s; * = no clean turn, longest turns used)")

            // Distances between every pair.
            let fp = clusters.filter { !$0.fingerprint.isEmpty }
            var pairs: [[String: Any]] = []
            print("\ncosine distance, every pair of clusters:")
            for i in fp.indices {
                for j in fp.indices where j > i {
                    let d = cosineDistance(fp[i].fingerprint, fp[j].fingerprint)
                    let same: Any = (fp[i].truth != nil && fp[j].truth != nil && fp[i].truth != "none" && fp[j].truth != "none") ? (fp[i].truth == fp[j].truth) : NSNull()
                    let scope = fp[i].rec == fp[j].rec ? "within" : "across"
                    print("  \(name(fp[i])) ↔ \(name(fp[j])): \(SpikeKit.f(Double(d), 3)) \(scope)\((same as? Bool).map { $0 ? " SAME person" : " different" } ?? "")")
                    pairs.append(["a": fp[i].key, "b": fp[j].key, "distance": d, "scope": scope, "same": same,
                                  "aTruth": fp[i].truth ?? NSNull(), "bTruth": fp[j].truth ?? NSNull()])
                }
            }
            report["pairs"] = pairs
            report["clusters"] = clusters.map { ["key": $0.key, "turns": $0.turns.count, "speech": $0.speech, "clean": $0.cleanSeconds,
                                                 "fallback": $0.fromFallback, "truth": $0.truth ?? NSNull()] as [String: Any] }

            // SpeakerManager: recording 1's clusters known, recording 2's matched.
            if inputs.count == 2 {
                var matches: [[String: Any]] = []
                print("\nSpeakerManager: recording 1's clusters as known speakers; recording 2's matched:")
                for th in thresholds {
                    var sm = SpeakerManager(speakerThreshold: th)
                    sm.initializeKnownSpeakers(fp.filter { $0.rec == 0 }.map {
                        Speaker(id: $0.key, name: $0.key, currentEmbedding: $0.fingerprint, duration: Float($0.speech), isPermanent: true)
                    })
                    var right = 0, wrong = 0, newOK = 0, newWrong = 0
                    var line: [String] = []
                    for c in fp where c.rec == 1 {
                        let (id, d) = sm.findSpeaker(with: c.fingerprint, speakerThreshold: th)
                        let known = fp.first { $0.key == id }
                        line.append("\(name(c))→\(known.map(name) ?? "new")(\(SpikeKit.f(Double(d), 2)))")
                        if let t = c.truth, t != "none" {
                            let existed = fp.contains { $0.rec == 0 && $0.truth == t }
                            if let k = known { if k.truth == t { right += 1 } else { wrong += 1 } }
                            else if existed { newWrong += 1 } else { newOK += 1 }
                        }
                        matches.append(["threshold": th, "cluster": c.key, "match": id ?? NSNull(), "distance": d])
                    }
                    let score = fp.contains { $0.truth != nil } ? "  [right \(right), wrong \(wrong), missed \(newWrong), new-and-new \(newOK)]" : ""
                    print("  \(th): " + line.joined(separator: ", ") + score)
                }
                report["speakerManager"] = matches
            }

            // Echo: a mic cluster active while a system cluster is, at a small distance.
            var echoes: [[String: Any]] = []
            print("\necho check (mic cluster while a system cluster talks):")
            for r in 0..<inputs.count {
                for m in fp where m.rec == r && m.role == "mic" {
                    for s in fp where s.rec == r && s.role == "system" {
                        let co = SpikeKit.coActive(m.turns, s.turns) / max(m.speech, 1e-9)
                        let d = cosineDistance(m.fingerprint, s.fingerprint)
                        let flag = co > 0.5 && d < 0.5
                        if co > 0.2 || d < 0.5 {
                            print("  \(name(m)) vs \(name(s)): \(SpikeKit.f(100 * co, 0))% of the mic cluster's speech overlaps, distance \(SpikeKit.f(Double(d), 3))\(flag ? "  ← ECHO" : "")")
                        }
                        echoes.append(["mic": m.key, "system": s.key, "coActive": co, "distance": d, "echo": flag,
                                       "micTruth": m.truth ?? NSNull(), "systemTruth": s.truth ?? NSNull()])
                    }
                }
            }
            report["echo"] = echoes

            // Live: LS-EEND on the system track, 100 ms chunks.
            if !a.flags.contains("no-live"), let x = audio["0/system"] {
                let ref = inputs[0].tracks.first { $0.role == "system" }?.rttm.map(SpikeKit.readRTTM) ?? []
                let offline = clusters.filter { $0.rec == 0 && $0.role == "system" }.flatMap(\.turns)
                report["live"] = try await live(x, variant: a["lseend"] ?? "dihard3", offline: offline, ref: ref)
            }
            finish(report, out, label)
        } catch {
            print("speaker bench failed: \(error)")
        }
    }

    static func finish(_ report: [String: Any], _ out: URL, _ label: String) {
        var r = report
        r["peakMiB"] = SpikeKit.peakMiB()
        let u = out.appendingPathComponent("\(label.replacingOccurrences(of: "/", with: "_"))-speakers.json")
        SpikeKit.writeJSON(r, to: u)
        print("\npeak RAM \(SpikeKit.f(SpikeKit.peakMiB(), 0)) MiB; wrote \(u.path)")
    }

    static func live(_ x: [Float], variant: String, offline: [SpikeKit.Turn], ref: [SpikeKit.Turn]) async throws -> [String: Any] {
        let v: LSEENDVariant = ["ami": .ami, "callhome": .callhome, "dihard2": .dihard2][variant] ?? .dihard3
        let l0 = SpikeKit.now()
        let dz = try await LSEENDDiarizer(variant: v, stepSize: .step100ms)
        let load = SpikeKit.now() - l0
        let chunk = Int(SpikeKit.sampleRate / 10)
        var lags: [Double] = [], compute: [Double] = []
        var pos = 0
        let c0 = SpikeKit.cpuSeconds(), w0 = SpikeKit.now()
        while pos < x.count {
            let end = min(x.count, pos + chunk)
            let s = SpikeKit.now()
            _ = try dz.process(samples: x[pos..<end], sourceSampleRate: SpikeKit.sampleRate)
            compute.append((SpikeKit.now() - s) * 1000)
            pos = end
            let fed = Double(pos) / SpikeKit.sampleRate
            let done = Double(dz.numFramesProcessed) * Double(1 / (dz.modelFrameHz ?? 10))
            lags.append(fed - done)
        }
        try dz.finalizeSession()
        // Each speaker's finalized segments, once the session is done (updates repeat segments that grow).
        let segs = dz.timeline.speakers.values.flatMap(\.finalizedSegments)
        let wall = SpikeKit.now() - w0, cpu = SpikeKit.cpuSeconds() - c0
        let dur = Double(x.count) / SpikeKit.sampleRate
        let hyp = segs.map { DERSpeakerSegment(speaker: "L\($0.speakerIndex)", start: Double($0.startTime), end: Double($0.endTime)) }
        let agree = DiarizationDER.compute(ref: offline.map { DERSpeakerSegment(speaker: $0.speaker, start: $0.start, end: $0.end) }, hyp: hyp)
        var out: [String: Any] = ["variant": variant, "loadSeconds": load, "rtf": wall / dur, "cpuPercent": 100 * cpu / wall,
                                  "lagMedian": SpikeKit.percentile(lags, 0.5), "lagP95": SpikeKit.percentile(lags, 0.95),
                                  "chunkMsMedian": SpikeKit.percentile(compute, 0.5), "chunkMsP95": SpikeKit.percentile(compute, 0.95),
                                  "speakers": Set(segs.map(\.speakerIndex)).count, "disagreementWithOffline": agree.der,
                                  "mapping": agree.mapping]
        print("\nlive LS-EEND (\(variant)) on the system track, 100 ms chunks: model \(SpikeKit.f(load)) s to load; \(Set(segs.map(\.speakerIndex)).count) speaker(s)")
        print("  finalized output runs \(SpikeKit.f(SpikeKit.percentile(lags, 0.5))) s behind the audio (p95 \(SpikeKit.f(SpikeKit.percentile(lags, 0.95))) s); \(SpikeKit.f(SpikeKit.percentile(compute, 0.5), 1)) ms per chunk (p95 \(SpikeKit.f(SpikeKit.percentile(compute, 0.95), 1))), RTF \(SpikeKit.f(wall / dur, 4)), CPU \(SpikeKit.f(100 * cpu / wall, 0))% of one core")
        print("  vs offline: \(SpikeKit.f(100 * agree.der, 1))% of offline speech labelled differently (live→offline \(agree.mapping))")
        if !ref.isEmpty {
            let d = DiarizationDER.compute(ref: ref.map { DERSpeakerSegment(speaker: $0.speaker, start: $0.start, end: $0.end) }, hyp: hyp)
            print("  DER vs labels \(SpikeKit.f(100 * d.der, 1))%")
            out["der"] = d.der
        }
        return out
    }

    static func name(_ c: Cluster) -> String { c.key + (c.fromFallback ? "*" : "") + (c.truth.map { "[\($0)]" } ?? "") }

    static func normalize(_ v: [Float]) -> [Float] {
        let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return n > 0 ? v.map { $0 / n } : v
    }

    static func mean(_ vs: [[Float]]) -> [Float] {
        guard let f = vs.first else { return [] }
        var s = [Float](repeating: 0, count: f.count)
        for v in vs { for i in s.indices { s[i] += v[i] } }
        return normalize(s)
    }

    static func cosineDistance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return .nan }
        return 1 - zip(normalize(a), normalize(b)).reduce(0) { $0 + $1.0 * $1.1 }
    }
}
