"""Builds MacRec-like two-track scenarios from the AMI Meeting Corpus (CC-BY-4.0), for --speaker-bench.

    python make_scenarios.py <spike dir> [--minutes 15]

Reads <spike dir>/data/ami-ihm-utt/*.parquet (edinburghcstr/ami, ihm: each person's own headset, per utterance) and
<spike dir>/data/ami-sdm-full/*.parquet (diarizers-community/ami, sdm: whole meetings from one distant mic, with
who-spoke-when). Writes <spike dir>/scenarios/<name>/{mic,system,system-opus}.wav and matching .rttm labels.

Each person's utterances are put at their real times, one track per person, then tracks are summed as below. A is
the first speaker of the meeting by id, B the next, and so on; ids are the same across ES2004a-d (the same 4 people).
"""
import argparse, glob, json, os, sys
import numpy as np
import pyarrow.parquet as pq
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # run with python -I
from common import SR, decode, write_wav, place, write_rttm, opus, die

ap = argparse.ArgumentParser()
ap.add_argument("root")
ap.add_argument("--minutes", type=float, default=15, help="keep the first N minutes of each meeting")
a = ap.parse_args()
limit = a.minutes * 60
out_root = os.path.join(a.root, "scenarios")


def people(meeting):
    """{speaker: (track, [(start, end)])} for one meeting, from the ihm utterances."""
    files = sorted(glob.glob(os.path.join(a.root, "data/ami-ihm-utt/*.parquet")))
    if not files: die("no ami-ihm-utt parquet files")
    by = {}
    for f in files:
        t = pq.read_table(f, filters=[("meeting_id", "=", meeting)])
        for r in t.to_pylist():
            s, e = float(r["begin_time"]), float(r["end_time"])
            if s >= limit: continue
            x = decode(r["audio"]["bytes"])
            spk = r["speaker_id"]
            trk, turns = by.get(spk, (np.zeros(int(limit * SR), dtype=np.float32), []))
            trk = place(trk, x, s)
            turns.append((s, min(e, s + len(x) / SR)))
            by[spk] = (trk, turns)
    if len(by) == 0: die(f"no utterances for {meeting}")
    n = int(limit * SR)
    return {k: (v[0][:n], v[1]) for k, v in sorted(by.items())}


def mix(ps, names):
    n = max(len(ps[k][0]) for k in names)
    x = np.zeros(n, dtype=np.float32)
    for k in names: x[:len(ps[k][0])] += ps[k][0]
    return x, [(s, e, k) for k in names for (s, e) in ps[k][1]]


def save(name, tracks, info):
    d = os.path.join(out_root, name)
    os.makedirs(d, exist_ok=True)
    for role, (x, turns) in tracks.items():
        write_wav(os.path.join(d, f"{role}.wav"), x)
        write_rttm(os.path.join(d, f"{role}.rttm"), role, turns)
        if role == "system":
            opus(os.path.join(d, "system.wav"), os.path.join(d, "system-opus.wav"))
            write_rttm(os.path.join(d, "system-opus.rttm"), "system-opus", turns)
    info["people"] = {role: sorted({t[2] for t in turns}) for role, (x, turns) in tracks.items()}
    with open(os.path.join(d, "scenario.json"), "w") as f: json.dump(info, f, indent=1)
    print(name, info["people"])


def call4(ps, meeting, name):
    A, B, C, D = list(ps)[:4]
    save(name, {"mic": mix(ps, [A]), "system": mix(ps, [B, C, D])}, {"meeting": meeting, "kind": "call with 4 people"})


a_ps = people("ES2004a")
A, B, C, D = list(a_ps)[:4]
save("1-call", {"mic": mix(a_ps, [A]), "system": mix(a_ps, [B])}, {"meeting": "ES2004a", "kind": "1:1 call"})
call4(a_ps, "ES2004a", "2-call4")
save("3-shared-mic", {"mic": mix(a_ps, [A, B]), "system": mix(a_ps, [C, D])}, {"meeting": "ES2004a", "kind": "two people on my mic"})

# 6: the call leaks into the mic: system at -20 dB, 50 ms late, added to the mic.
mic, mic_turns = mix(a_ps, [A])
sysx, sys_turns = mix(a_ps, [B, C, D])
leak = np.concatenate([np.zeros(int(0.05 * SR), dtype=np.float32), sysx])[:len(mic)] * (10 ** (-20 / 20))
save("6-echo", {"mic": (mic + leak, mic_turns), "system": (sysx, sys_turns)},
     {"meeting": "ES2004a", "kind": "call with 4 people, system leaks into the mic at -20 dB, 50 ms late",
      "echo_labels_note": "mic.rttm lists only A; the leaked voices are not labelled on the mic"})

# 5: the same people again, in a later meeting.
b_ps = people("ES2004b")
call4(b_ps, "ES2004b", "5-call4-later")

# 4: an in-room meeting on one distant mic (diarizers-community/ami sdm has whole meetings with labels).
want = set(a_ps)
pick = None
for f in sorted(glob.glob(os.path.join(a.root, "data/ami-sdm-full/*.parquet"))):
    pf = pq.ParquetFile(f)
    for i in range(pf.num_row_groups):
        meta = pf.read_row_group(i, columns=["speakers"]).to_pylist()
        for j, r in enumerate(meta):
            if set(r["speakers"]) == want:   # ES2004a-d share these 4 people; take the meeting that starts the series
                row = pf.read_row_group(i).slice(j, 1).to_pylist()[0]
                path = (row["audio"] or {}).get("path") or ""
                if pick is None or "ES2004a" in path: pick = row
        if pick and "ES2004a" in ((pick["audio"] or {}).get("path") or ""): break
if pick is None:
    print("4-room: no meeting with ES2004's speakers in ami-sdm-full", file=sys.stderr)
else:
    x = decode(pick["audio"]["bytes"])[: int(limit * SR)]
    turns = [(s, min(e, limit), k) for s, e, k in zip(pick["timestamps_start"], pick["timestamps_end"], pick["speakers"]) if s < limit]
    save("4-room", {"mic": (x, turns)}, {"meeting": "ES2004 series", "kind": "in-room meeting, one distant mic",
                                         "audio_path": (pick["audio"] or {}).get("path")})
