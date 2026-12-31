"""Results tables (markdown) from the JSON the benches wrote to <spike dir>/out.

    python summarize.py <spike dir>
"""
import glob, json, os, re, statistics as st, sys

R = sys.argv[1]
O = os.path.join(R, "out")


def load(name):
    p = os.path.join(O, name)
    return json.load(open(p)) if os.path.exists(p) else None


def pct(x, d=1):
    return "-" if x is None else f"{100 * x:.{d}f}"


def num(x, d=2):
    return "-" if x is None else f"{x:.{d}f}"


out = []
w = out.append

# 1. Speaker separation.
w("### Telling people apart (offline, pyannote community-1 via FluidAudio)\n")
w("Each track diarized on its own; 15 minutes of AMI ES2004a/b per scenario. DER at 0 s collar (0.25 s in brackets), overlap scored.")
w("Labels are AMI's utterance spans, which count pauses inside an utterance as speech, so most DER here is *miss*; *confusion* (speech given to the wrong person) is the separation number.\n")
w("| scenario | track | people | clusters | DER % | confusion % | DER % (Opus 24 kbps system) | confusion % (Opus) | clusters (Opus) | RTF |")
w("|---|---|---|---|---|---|---|---|---|---|")
names = ["1-call", "2-call4", "3-shared-mic", "4-room", "6-echo"]
for n in names:
    a, b = load(f"{n}-speakers.json"), load(f"{n}-opus-speakers.json")
    if not a: continue
    for t in a["tracks"]:
        o = next((x for x in (b or {}).get("tracks", []) if x["role"] == t["role"]), None) if b else None
        sys_o = o and t["role"] == "system"
        opus_der = f"{pct(o.get('der'))} ({pct(o.get('der_collar'))})" if sys_o else "same track"
        opus_conf = pct(o.get('confusion')) if sys_o else ""
        opus_cl = str(o["clusters"]) if sys_o else ""
        w(f"| {n} | {t['role']} | {t.get('labelled', '-')} | {t['clusters']} | {pct(t.get('der'))} ({pct(t.get('der_collar'))}) | {pct(t.get('confusion'))} | {opus_der} | {opus_conf} | {opus_cl} | {num(t['rtf'], 4)} |")
w("")

# 2. Distances.
w("### Fingerprint distances (cosine, mean WeSpeaker embedding of clean turns > 2 s)\n")
same, diff, same_x, diff_x = [], [], [], []
for f in glob.glob(os.path.join(O, "*-speakers.json")):
    j = json.load(open(f))
    for p in j.get("pairs", []):
        if p.get("same") is None: continue
        (same if p["same"] else diff).append(p["distance"])
        if p["scope"] == "across": (same_x if p["same"] else diff_x).append(p["distance"])


def rng(a):
    return f"{min(a):.2f} / {st.median(a):.2f} / {max(a):.2f} (n={len(a)})" if a else "-"


w("| pairs | min / median / max |\n|---|---|")
w(f"| same person, across two recordings | {rng(same_x)} |")
w(f"| different people, across two recordings | {rng(diff_x)} |")
w(f"| same person, any (incl. echo of a call voice on the mic) | {rng(same)} |")
w(f"| different people, any | {rng(diff)} |\n")

# 3. SpeakerManager thresholds.
for v in ["", "-opus"]:
    j = load(f"5-again{v}-speakers.json")
    if not j: continue
    truth = {c["key"]: c.get("truth") for c in j["clusters"]}
    known = {t for k, t in truth.items() if k.startswith("1/") and t not in (None, "none")}
    w(f"### Recognising people again: ES2004a clusters known, ES2004b matched{' (Opus system track)' if v else ''}\n")
    w("| threshold | right | wrong person | missed (said new) | new, correctly |\n|---|---|---|---|---|")
    by = {}
    for m in j.get("speakerManager", []):
        by.setdefault(m["threshold"], []).append(m)
    for th in sorted(by):
        r = wr = miss = new = 0
        for m in by[th]:
            t = truth.get(m["cluster"])
            if t in (None, "none"): continue
            mt = truth.get(m["match"]) if m["match"] else None
            if m["match"]:
                r += mt == t; wr += mt != t
            else:
                miss += t in known; new += t not in known
        w(f"| {th:.2f} | {r} | {wr} | {miss} | {new} |")
    w("")

# 4. Echo.
w("### Echo (system leaking into the mic at −20 dB, 50 ms late)\n")
for n in ["6-echo", "6-echo-opus", "2-call4"]:
    j = load(f"{n}-speakers.json")
    if not j: continue
    e = [x for x in j.get("echo", []) if x["echo"]]
    w(f"- {n}: mic clusters {sum(1 for c in j['clusters'] if '/mic/' in c['key'])}; flagged echo pairs {len(e)}: " +
      ", ".join(f"{x['mic']}[{x.get('micTruth')}]≈{x['system']}[{x.get('systemTruth')}] d={x['distance']:.2f} overlap {100 * x['coActive']:.0f}%" for x in e))
w("")

# 5. Live diarization.
w("### Live diarization (LS-EEND dihard3, system track, 100 ms chunks)\n")
w("| scenario | speakers found / real | lag behind audio (median / p95) | ms per 100 ms chunk (median / p95) | DER % | differs from offline % |")
w("|---|---|---|---|---|---|")
for n in ["1-call", "1-call-opus", "2-call4", "2-call4-opus", "3-shared-mic", "3-shared-mic-opus", "6-echo"]:
    j = load(f"{n}-speakers.json")
    if not j or "live" not in j: continue
    l = j["live"]; sysreal = next((t.get("labelled") for t in j["tracks"] if t["role"] == "system"), "-")
    w(f"| {n} | {l['speakers']} / {sysreal} | {num(l['lagMedian'])} / {num(l['lagP95'])} s | {num(l['chunkMsMedian'], 1)} / {num(l['chunkMsP95'], 1)} | {pct(l.get('der'))} | {pct(l.get('disagreementWithOffline'))} |")
w("")

# RAM / speed.
peaks = [json.load(open(f)).get("peakMiB") for f in glob.glob(os.path.join(O, "*-speakers.json"))]
rtfs = [t["rtf"] for f in glob.glob(os.path.join(O, "*-speakers.json")) for t in json.load(open(f))["tracks"]]
if peaks: w(f"Offline diarization: RTF {min(rtfs):.4f}–{max(rtfs):.4f} per track (15 min of audio in ~{900 * st.median(rtfs):.0f} s); peak RAM of the bench process {min(peaks):.0f}–{max(peaks):.0f} MiB.\n")

# 6. Languages.
w("### Hindi, English, Hinglish (10-minute mixed meeting: FLEURS hi_in + en_us, MUCS 2021 Hindi-English)\n")
for t in ["ref", "diar"]:
    j = load(f"meeting-{t}-lang{'-ref' if t == 'ref' else ''}.json")
    if not j or "scores" not in j: continue
    s = j["scores"]
    w(f"WER %, {'reference turns' if t == 'ref' else 'diarized turns'}:\n")
    w("| option | Hindi | English | Hinglish |\n|---|---|---|---|")
    for k in ["tiny-hi", "tiny-en", "apple-hi", "apple-en", "auto"]:
        if f"{k}.hi" in s: w(f"| {k} | {num(s.get(f'{k}.hi'), 1)} | {num(s.get(f'{k}.en'), 1)} | {num(s.get(f'{k}.hinglish'), 1)} |")
    if any(f"{k}.hi.cer" in s for k in ["tiny-hi"]):
        w("\nScript-independent CER % (both sides transliterated to Latin; accents and vowels dropped):\n")
        w("| option | Hindi | English | Hinglish |\n|---|---|---|---|")
        for k in ["tiny-hi", "tiny-en", "apple-hi", "apple-en", "auto"]:
            if f"{k}.hi.cer" in s: w(f"| {k} | {num(s.get(f'{k}.hi.cer'), 1)} | {num(s.get(f'{k}.en.cer'), 1)} | {num(s.get(f'{k}.hinglish.cer'), 1)} |")
    w(f"\ntinylid: Hindi {pct(s.get('lid.hi'), 0)}% right, English {pct(s.get('lid.en'), 0)}% right; Hinglish turns → {s.get('lid.hinglish')}\n")
    w("| model | load s | RAM MiB | RTF (of speech) |\n|---|---|---|---|")
    for k, v in sorted(j["stats"].items()):
        w(f"| {k} | {num(v.get('load'))} | {num(v.get('mib'), 0)} | {num(v.get('rtf'), 4)} |")
    w("")

# 7. Translation.
w("### Translation (one line at a time)\n")
w("| lines | engine | load s | ms/line median | p95 | CPU (this process) | chrF |\n|---|---|---|---|---|---|---|")
for n in ["lines-hi-en", "lines-en-hi", "lines-hinglish"]:
    j = load(f"{n}-translate.json")
    if not j: continue
    for k in ["apple", "apple-lowlatency", "tiny-beam4", "tiny-beam1"]:
        v = j.get(k)
        if not v: continue
        note = f" ({v['note']})" if v.get("note") else ""
        w(f"| {n[6:]} | {k}{note} | {num(v.get('load'))} | {num(v.get('msMedian'), 0)} | {num(v.get('msP95'), 0)} | {num(v.get('cpuPercent'), 0)}% | {num(v.get('chrF'), 1)} |")
w("")

# 8. Captions + translation.
L = os.path.join(O, "logs")
def last(f, pat):
    p = os.path.join(L, f)
    if not os.path.exists(p): return "-"
    m = [l.strip() for l in open(p) if re.search(pat, l)]
    return m[-1] if m else "-"
w("### Live captions with translation on the side (3 min, 2 tracks, a line every 3 s)\n")
w(f"- captions alone: `{last('live-captions-alone.txt', 'caption bench done')}`")
for e in ["apple", "tiny-beam4"]:
    w(f"- captions + {e}: `{last(f'live-captions-with-{e}.txt', 'caption bench done')}`")
    j = load(f"live-{e}-translate.json")
    if j and j.get(e): w(f"  - {e} while captions run: {num(j[e]['msMedian'], 0)} ms median, {num(j[e]['msP95'], 0)} ms p95 per line ({j[e]['count']} lines)")
print("\n".join(out))
