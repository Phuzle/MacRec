"""Builds the Hindi / English / Hinglish test data for --lang-bench and --translate-bench.

    python make_langdata.py <spike dir> [--minutes 10] [--seed 7]

Reads <spike dir>/data/fleurs/{hi_in,en_us}-test.parquet (google/fleurs, CC-BY-4.0) and
<spike dir>/data/mucs-hf/*.parquet (MUCS 2021 Hindi-English test set, OpenSLR 104, CC BY-SA 4.0; Hugging Face copy
dianavdavidson/MUCS-Hinglish). Writes to <spike dir>/lang/:

  meeting.wav        one track, ~N minutes, utterances from different speakers, mixing Hindi, English and Hinglish
  meeting.ref.tsv    start, end, speaker, lang (hi | en | hinglish), reference text: one row per utterance
  meeting.rttm       who spoke when
  lines-hi-en.tsv    id, source, reference: 100 FLEURS sentences, Hindi -> English (same FLORES ids in both)
  lines-en-hi.tsv    the same 100 the other way
  lines-hinglish.tsv 50 MUCS lines (no reference translation)
"""
import argparse, glob, os, random, sys
import numpy as np
import pyarrow.parquet as pq
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # run with python -I
from common import SR, decode, write_wav, write_rttm, die

ap = argparse.ArgumentParser()
ap.add_argument("root")
ap.add_argument("--minutes", type=float, default=10)
ap.add_argument("--seed", type=int, default=7)
a = ap.parse_args()
rnd = random.Random(a.seed)
out = os.path.join(a.root, "lang")
os.makedirs(out, exist_ok=True)


def rows(pattern, cols):
    files = sorted(glob.glob(os.path.join(a.root, pattern)))
    if not files: die(f"missing {pattern}")
    for f in files:
        pf = pq.ParquetFile(f)
        for i in range(pf.num_row_groups):
            yield from pf.read_row_group(i, columns=cols).to_pylist()


def clean(t):
    return " ".join((t or "").replace("\t", " ").split())


fl = {}
for lang, f in (("hi", "data/fleurs/hi_in-test.parquet"), ("en", "data/fleurs/en_us-test.parquet")):
    fl[lang] = list(rows(f, ["id", "raw_transcription", "transcription", "gender", "audio"]))
mucs = list(rows("data/mucs-hf/*.parquet", ["segment_id", "speaker_id", "transcript", "audio"]))
print(f"fleurs hi {len(fl['hi'])}, en {len(fl['en'])}; mucs {len(mucs)}")

# --- translation lines: FLEURS hi_in and en_us share FLORES sentence ids.
def by_id(rs):
    d = {}
    for r in rs: d.setdefault(r["id"], clean(r["raw_transcription"]))
    return d
hi_id, en_id = by_id(fl["hi"]), by_id(fl["en"])
shared = sorted(set(hi_id) & set(en_id))
rnd.shuffle(shared)
pick = shared[:100]
with open(os.path.join(out, "lines-hi-en.tsv"), "w") as f:
    for i in pick: f.write(f"{i}\t{hi_id[i]}\t{en_id[i]}\n")
with open(os.path.join(out, "lines-en-hi.tsv"), "w") as f:
    for i in pick: f.write(f"{i}\t{en_id[i]}\t{hi_id[i]}\n")
ms = [r for r in mucs if len(clean(r["transcript"]).split()) >= 6]
with open(os.path.join(out, "lines-hinglish.tsv"), "w") as f:
    for r in rnd.sample(ms, min(50, len(ms))): f.write(f"{r['segment_id']}\t{clean(r['transcript'])}\t\n")
print(f"translation lines: {len(pick)} each way ({len(shared)} shared ids), hinglish {min(50, len(ms))}")

# --- the meeting: utterances not used as translation lines, one speaker each, ~1/3 of each kind.
used = set(pick)
pools = {
    "hi": [r for r in fl["hi"] if r["id"] not in used],
    "en": [r for r in fl["en"] if r["id"] not in used],
    "hinglish": ms,
}
for p in pools.values(): rnd.shuffle(p)
# MUCS speakers recur; take each speaker once so every turn is a different voice.
seen, hg = set(), []
for r in pools["hinglish"]:
    if r["speaker_id"] in seen: continue
    seen.add(r["speaker_id"]); hg.append(r)
pools["hinglish"] = hg

track = np.zeros(0, dtype=np.float32)
t, ref, turns, n = 0.4, [], [], 0
order = ["hi", "en", "hinglish"]
while t < a.minutes * 60:
    lang = order[n % 3] if n % 4 else rnd.choice(order)
    if not pools[lang]: break
    r = pools[lang].pop()
    x = decode(r["audio"]["bytes"])
    x = x / max(1e-3, float(np.abs(x).max())) * 0.5
    spk = f"{lang}-{n:03d}"
    text = clean(r.get("raw_transcription") or r.get("transcript"))
    track = np.concatenate([track, np.zeros(int(t * SR) - len(track), dtype=np.float32), x])
    ref.append((t, t + len(x) / SR, spk, lang, text)); turns.append((t, t + len(x) / SR, spk))
    t += len(x) / SR + rnd.uniform(0.5, 1.0)
    n += 1
write_wav(os.path.join(out, "meeting.wav"), track)
write_rttm(os.path.join(out, "meeting.rttm"), "meeting", turns)
with open(os.path.join(out, "meeting.ref.tsv"), "w") as f:
    for s, e, spk, lang, text in ref: f.write(f"{s:.3f}\t{e:.3f}\t{spk}\t{lang}\t{text}\n")
cnt = {k: sum(1 for r in ref if r[3] == k) for k in order}
print(f"meeting: {len(track) / SR / 60:.1f} min, {len(ref)} turns {cnt}")
