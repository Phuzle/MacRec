# Spike results: speakers, Hindi / English / Hinglish, live translation

Measure only: no product UI, settings or docs. Measured 2026-12-31 on an Apple M5 (16 GB), macOS 27.3.1, Swift 6.4.4,
debug build of `--speaker-bench`, `--lang-bench` and `--translate-bench` (see `Sources/MacRec/Spike`). Data and bench
output live outside the repo (`<spike dir>` below); nothing from real recordings is in here.

## Answers

1. **Telling people apart: yes.** Offline diarization (FluidAudio 0.18.8, pyannote community-1 + VBx clustering) on
   each track found the right number of people on every clean track (1, 2, 3 and 4 people), with 0–3.7 % of speech given
   to the wrong person. It runs at RTF ≈ 0.01 (15 min of audio in ~9 s). Call-quality audio (Opus 24 kbps) sometimes
   splits one voice into two clusters (2 of 4 system tracks).
2. **Recognising people again: yes, with margin.** One fingerprint per cluster recognised all 4 ES2004 people in the
   next meeting, plain and Opus, at every threshold tried (0.5–0.7). Same person across meetings: cosine distance
   0.05–0.14; different people: 0.57 and up. **Pick 0.4**, not the default 0.65: the closest two different people
   (two women, on one distant mic) were 0.57 apart.
   Echo works too: the call leaking into the mic shows up as extra mic clusters at distance 0.03–0.09 from the
   system-track clusters, talking at the same time 95 % of the time; all 3 were flagged.
3. **Hindi / English / Hinglish turn by turn: yes, with tinyasr's Hindi model as the default.** tinylid picked the right
   language on every Hindi and English turn (43/43 on reference turns, 67/67 on diarized turns), and called every
   Hinglish turn Hindi. The Hindi model (hi-mr-ur) is the best option for Hinglish (44 % WER against 90–96 % for English
   models) and is also usable on English (18 % WER vs 12 %), so "tinylid → that model" is the rule. tinyasr gives **no
   per-word or per-turn score** (results are only text, start, end, join), so a model can't be picked by score after
   the fact. Apple's hi-IN SpeechTranscriber writes Hindi in **Latin letters** ("yeh report Iraq ke prati…"), so its
   WER against Devanagari references is meaningless (~100 %). On a script-independent score (both sides transliterated,
   accents and vowels dropped, character error rate) it trails tinyasr on Hindi (18.9 % vs 5.7 %), matches it on
   Hinglish (34.7 % vs 33.8 %; 36.2 % vs 43.5 % on diarized turns) and does well on English (8.1 %).
4. **Live translation fast enough for captions: yes.** tinytranslate needs 19–22 ms per line (p95 ≤ 40 ms), Apple's
   on-device Translation 460–560 ms (p95 ≤ 930 ms). Captions alone: final text 0.98 s behind the audio; with a line
   translated every 3 s on the side: 0.97 s with either engine. Apple scores higher (chrF 64.8 vs 55.5 Hindi → English,
   44.0 vs 35.1 English → Hindi).

## What didn't work / caveats

- **Apple Translation, headless, needs the macOS 26 SDK stamp.** `TranslationSession(installedSource:target:)` (macOS 26)
  needs no SwiftUI view, but in a binary whose `LC_BUILD_VERSION` says it was built with an SDK older than 26, the
  installed languages read as *supported*, and `translate` fails with `notInstalled`. SwiftPM stamps this package's
  binary with its deployment target (sdk 15.0). The bench was run from a copy re-stamped with `vtool` (`run-all.sh`
  does this). To ship it, the app would need the real SDK version in its build stamp.
- `TranslationSession.Strategy.lowLatency` (macOS 26.4) failed with "Unable to Translate" for hi ↔ en.
- Live diarization (LS-EEND) is weak on calls: it lags 1.0 s and costs ~1 ms per 100 ms chunk, but it found 2 voices
  for 1 (1:1 call) and 2 for 3 (4-person call), with live DER 27–58 % (dihard3). The `callhome` variant found 3 of 3
  (DER 45.9 %), and `ami` found 3 of 3 (DER 36.8 %, but it is trained on AMI, so that number is flattering). Offline
  diarization after the recording is the dependable path; live numbering doesn't line up with the offline numbering.
- Apple hi-IN speech (installed for this run) outputs romanized Hindi, not Devanagari; a product would need to
  transliterate one way or the other to mix it with tinyasr. `mul-IN` is also offered and wasn't tried.
- AMI labels are utterance spans, which count pauses inside an utterance as speech; most DER below is *miss*.
  *Confusion* is the separation number.
- Hinglish references (MUCS) write Hindi words in Devanagari and English words in Latin script; a model that writes
  the English words in Devanagari, or the reverse, scores as wrong even when it heard them right.
- In the language meeting every turn is a different voice (59), which diarization folds into 8 clusters; that data
  is for languages, not speakers.
- RAM: bench processes peaked at 450–850 MiB (diarizer) and ~150 MiB (translation). Apple's translation runs in
  `translationd` (~280 MiB resident, ~13 ms CPU per line); its CPU isn't in the per-process numbers.

## Numbers

### Telling people apart (offline, pyannote community-1 via FluidAudio)

Each track diarized on its own; 15 minutes of AMI ES2004a/b per scenario. DER at 0 s collar (0.25 s in brackets), overlap scored.
Labels are AMI's utterance spans, which count pauses inside an utterance as speech, so most DER here is *miss*; *confusion* (speech given to the wrong person) is the separation number.

| scenario | track | people | clusters | DER % | confusion % | DER % (Opus 24 kbps system) | confusion % (Opus) | clusters (Opus) | RTF |
|---|---|---|---|---|---|---|---|---|---|
| 1-call | mic | 1 | 1 | 8.9 (6.0) | 0.0 | same track |  |  | 0.0097 |
| 1-call | system | 1 | 1 | 22.2 (17.9) | 0.0 | 27.0 (22.8) | 3.6 | 2 | 0.0094 |
| 2-call4 | mic | 1 | 1 | 8.9 (6.0) | 0.0 | same track |  |  | 0.0098 |
| 2-call4 | system | 3 | 3 | 25.7 (20.2) | 2.4 | 26.5 (21.0) | 3.0 | 3 | 0.0104 |
| 3-shared-mic | mic | 2 | 2 | 17.7 (14.1) | 0.6 | same track |  |  | 0.0108 |
| 3-shared-mic | system | 2 | 2 | 21.8 (16.5) | 1.5 | 26.5 (20.7) | 5.3 | 3 | 0.0095 |
| 4-room | mic | 4 | 4 | 28.8 (23.7) | 3.7 | same track |  |  | 0.0092 |
| 6-echo | mic | 1 | 4 | 106.5 (108.7) | 6.2 | same track |  |  | 0.0113 |
| 6-echo | system | 3 | 3 | 25.7 (20.2) | 2.4 | 26.5 (21.0) | 3.0 | 3 | 0.0104 |

### Fingerprint distances (cosine, mean WeSpeaker embedding of clean turns > 2 s)

| pairs | min / median / max |
|---|---|
| same person, across two recordings | 0.05 / 0.11 / 0.14 (n=8) |
| different people, across two recordings | 0.68 / 0.94 / 1.03 (n=24) |
| same person, any (incl. echo of a call voice on the mic) | 0.05 / 0.12 / 0.73 (n=10) |
| different people, any | 0.57 / 0.93 / 1.03 (n=96) |

### Recognising people again: ES2004a clusters known, ES2004b matched

| threshold | right | wrong person | missed (said new) | new, correctly |
|---|---|---|---|---|
| 0.50 | 4 | 0 | 0 | 0 |
| 0.60 | 4 | 0 | 0 | 0 |
| 0.65 | 4 | 0 | 0 | 0 |
| 0.70 | 4 | 0 | 0 | 0 |

### Recognising people again: ES2004a clusters known, ES2004b matched (Opus system track)

| threshold | right | wrong person | missed (said new) | new, correctly |
|---|---|---|---|---|
| 0.50 | 4 | 0 | 0 | 0 |
| 0.60 | 4 | 0 | 0 | 0 |
| 0.65 | 4 | 0 | 0 | 0 |
| 0.70 | 4 | 0 | 0 | 0 |

### Echo (system leaking into the mic at −20 dB, 50 ms late)

- 6-echo: mic clusters 4; flagged echo pairs 3: 1/mic/S2[none]≈1/system/S1[MEO015] d=0.09 overlap 96%, 1/mic/S3[none]≈1/system/S2[FEE016] d=0.03 overlap 95%, 1/mic/S4[none]≈1/system/S3[MEE014] d=0.04 overlap 95%
- 6-echo-opus: mic clusters 4; flagged echo pairs 3: 1/mic/S2[none]≈1/system/S1[MEO015] d=0.09 overlap 96%, 1/mic/S3[none]≈1/system/S3[FEE016] d=0.04 overlap 95%, 1/mic/S4[none]≈1/system/S2[MEE014] d=0.04 overlap 96%
- 2-call4: mic clusters 1; flagged echo pairs 0: 

### Live diarization (LS-EEND dihard3, system track, 100 ms chunks)

| scenario | speakers found / real | lag behind audio (median / p95) | ms per 100 ms chunk (median / p95) | DER % | differs from offline % |
|---|---|---|---|---|---|
| 1-call | 2 / 1 | 1.00 / 1.00 s | 1.0 / 1.2 | 27.0 | 30.4 |
| 1-call-opus | 2 / 1 | 1.00 / 1.00 s | 1.0 / 1.1 | 27.1 | 34.4 |
| 2-call4 | 2 / 3 | 1.00 / 1.00 s | 1.0 / 1.1 | 51.8 | 52.9 |
| 2-call4-opus | 2 / 3 | 1.00 / 1.00 s | 1.0 / 1.1 | 51.5 | 52.0 |
| 3-shared-mic | 2 / 2 | 1.00 / 1.00 s | 1.0 / 1.1 | 58.3 | 64.0 |
| 3-shared-mic-opus | 2 / 2 | 1.00 / 1.00 s | 1.0 / 1.1 | 58.2 | 64.8 |
| 6-echo | 2 / 3 | 1.00 / 1.00 s | 1.0 / 1.1 | 51.8 | 52.9 |

Offline diarization: RTF 0.0078–0.0114 per track (15 min of audio in ~9 s); peak RAM of the bench process 447–843 MiB.

### Hindi, English, Hinglish (10-minute mixed meeting: FLEURS hi_in + en_us, MUCS 2021 Hindi-English)

WER %, reference turns:

| option | Hindi | English | Hinglish |
|---|---|---|---|
| tiny-hi | 12.6 | 17.7 | 44.4 |
| tiny-en | 100.0 | 11.9 | 95.7 |
| apple-hi | 100.4 | 13.2 | 93.2 |
| apple-en | 101.4 | 10.1 | 91.3 |
| auto | 12.6 | 11.9 | 44.4 |

Script-independent CER % (both sides transliterated to Latin; accents and vowels dropped):

| option | Hindi | English | Hinglish |
|---|---|---|---|
| tiny-hi | 5.7 | 7.5 | 33.8 |
| tiny-en | 91.7 | 4.7 | 84.1 |
| apple-hi | 18.9 | 8.1 | 34.7 |
| apple-en | 38.0 | 5.7 | 48.1 |
| auto | 5.7 | 4.7 | 33.8 |

tinylid: Hindi 100% right, English 100% right; Hinglish turns → {'hi': 16}

| model | load s | RAM MiB | RTF (of speech) |
|---|---|---|---|
| apple-en | 0.00 | - | 0.0133 |
| apple-hi | 0.00 | - | 0.0179 |
| tiny-en | 0.11 | 0 | 0.0053 |
| tiny-hi | 0.11 | 17 | 0.0095 |
| tinylid | 0.01 | 13 | 0.0019 |

WER %, diarized turns:

| option | Hindi | English | Hinglish |
|---|---|---|---|
| tiny-hi | 18.7 | 19.5 | 51.2 |
| tiny-en | 100.0 | 15.4 | 94.2 |
| apple-hi | 100.0 | 16.5 | 90.8 |
| apple-en | 100.8 | 11.9 | 89.9 |
| auto | 18.7 | 15.4 | 51.2 |

Script-independent CER % (both sides transliterated to Latin; accents and vowels dropped):

| option | Hindi | English | Hinglish |
|---|---|---|---|
| tiny-hi | 11.2 | 9.7 | 43.5 |
| tiny-en | 93.4 | 8.7 | 81.5 |
| apple-hi | 25.2 | 11.5 | 36.2 |
| apple-en | 42.9 | 8.4 | 52.1 |
| auto | 11.2 | 8.7 | 43.5 |

tinylid: Hindi 100% right, English 100% right; Hinglish turns → {'hi': 21}

| model | load s | RAM MiB | RTF (of speech) |
|---|---|---|---|
| apple-en | 0.00 | - | 0.0179 |
| apple-hi | 0.00 | - | 0.0239 |
| tiny-en | 0.07 | 0 | 0.0073 |
| tiny-hi | 0.07 | 16 | 0.0111 |
| tinylid | 0.01 | 2 | 0.0021 |

### Translation (one line at a time)

| lines | engine | load s | ms/line median | p95 | CPU (this process) | chrF |
|---|---|---|---|---|---|---|
| hi-en | apple | 0.92 | 457 | 719 | 3% | 64.8 |
| hi-en | apple-lowlatency (failed: Unable to Translate) | 0.00 | - | - | 0% | - |
| hi-en | tiny-beam4 | 0.02 | 19 | 33 | 399% | 55.5 |
| hi-en | tiny-beam1 | 0.01 | 15 | 46 | 380% | 55.1 |
| en-hi | apple | 0.82 | 562 | 926 | 2% | 44.0 |
| en-hi | apple-lowlatency (failed: Unable to Translate) | 0.00 | - | - | 0% | - |
| en-hi | tiny-beam4 | 0.02 | 22 | 40 | 399% | 35.1 |
| en-hi | tiny-beam1 | 0.02 | 14 | 24 | 398% | 33.4 |
| hinglish | apple | 0.40 | 302 | 587 | 5% | - |
| hinglish | apple-lowlatency (failed: Unable to Translate) | 0.00 | - | - | 0% | - |
| hinglish | tiny-beam4 | 0.02 | 11 | 25 | 398% | - |
| hinglish | tiny-beam1 | 0.01 | 8 | 17 | 397% | - |

### Live captions with translation on the side (3 min, 2 tracks, a line every 3 s)

- captions alone: `caption bench done: 180 s wall, this process 3.6 s CPU (2.0% of one core); volatile delay median 0.03 s, p90 0.04 s (1094); final delay median 0.98 s, p90 1.29 s (34)`
- captions + apple: `caption bench done: 180 s wall, this process 3.0 s CPU (1.7% of one core); volatile delay median 0.03 s, p90 0.04 s (1092); final delay median 0.97 s, p90 1.30 s (34)`
  - apple while captions run: 470 ms median, 684 ms p95 per line (60 lines)
- captions + tiny-beam4: `caption bench done: 180 s wall, this process 3.1 s CPU (1.7% of one core); volatile delay median 0.03 s, p90 0.04 s (1124); final delay median 0.97 s, p90 1.26 s (34)`
  - tiny-beam4 while captions run: 34 ms median, 50 ms p95 per line (60 lines)

LS-EEND variants on the 4-person call (system track, 3 people): dihard3 2 speakers, DER 51.8 %; callhome 3, DER 45.9 %;
ami 3, DER 36.8 % (trained on AMI). Lag 1.0 s and ~1 ms per chunk for all three; fed faster than real time, so its
"102 % of one core" is a burst: in real time that is ~1 % of one core.

Apple's speech process during the 2-track caption run: ≈ 9 % of one core (one sample, approximate). tinytranslate ran
at 4 threads (the performance cores): 19 ms of wall time is ~80 ms of CPU per line, ~3 % of one core at a line every 3 s.

## How it was run

```bash
scripts/vendor-tiny.sh                     # tinyasr c2e03f2, tinytranslate 7a5531c → Vendor/tiny (git-ignored)
swift build
python -I scripts/spike/make_scenarios.py <spike dir>   # AMI ES2004a/b → <spike dir>/scenarios
python -I scripts/spike/make_langdata.py <spike dir>    # FLEURS + MUCS → <spike dir>/lang
scripts/spike/run-all.sh <spike dir>                    # every bench → <spike dir>/out
python -I scripts/spike/summarize.py <spike dir>        # the tables above
```

The Python scripts need `pyarrow`, `numpy` and `soundfile` (here: `uv run --no-project --python 3.12 --with …`).
Each bench also takes a MacRec recording instead of WAVs: `MacRec --speaker-bench <recording> [<recording2>]`,
`--lang-bench <recording> --models <dir>`, `--translate-bench <recording> --pair hi-en --models <dir>` (it reads
`transcript.json`).

Scenarios (15 minutes of each meeting; each person's headset utterances placed at their own times):
1. 1:1 call: mic A, system B. 2. Call with 4: mic A, system B + C + D. 3. Shared mic: mic A + B, system C + D.
4. In-room: AMI single distant mic, all 4. 5. Scenario 2 from ES2004a, then from ES2004b (recognition).
6. Echo: scenario 2 with the system track added to the mic at −20 dB, 50 ms late. Every system track also through
Opus 24 kbps (`libopus`, voip).

## Data and models

| dataset | licence | used for |
|---|---|---|
| AMI Meeting Corpus, ES2004a–b (`edinburghcstr/ami` ihm test; `diarizers-community/ami` sdm test) | CC BY 4.0 | scenarios 1–6, labels |
| FLEURS `hi_in`, `en_us` test (`google/fleurs`) | CC BY 4.0 | Hindi / English turns; 100 shared FLORES sentences as reference translations |
| MUCS 2021 Hindi-English test (OpenSLR 104; segmented copy `dianavdavidson/MUCS-Hinglish`) | CC BY-SA 4.0 | Hinglish turns, 50 Hinglish lines |

tinyasr (Apache-2.0) at `c2e03f26442ab2e4b9e14c3919a85eede2f86d84`, tinytranslate (Apache-2.0) at
`7a5531ca12c0712394664dd7dc9f94d888c9a6c5`; models from `raw.githubusercontent.com/dkaraush/<repo>/<commit>/models/`
(that source worked; the Hugging Face fallback wasn't needed). FluidAudio (Apache-2.0) 0.18.8 with the `Diarizer`
trait (supported by this toolchain); its Core ML models download to FluidAudio's own cache on first use.

| file | source | SHA-256 |
|---|---|---|
| `data/ami-ihm-utt/test-00000.parquet` | https://huggingface.co/datasets/edinburghcstr/ami/resolve/main/ihm/test-00000-of-00004.parquet | `d95920dccc6924c15215239461bf5d1152fe07c9c61add073bd12da26dd602e0` |
| `data/ami-ihm-utt/test-00001.parquet` | https://huggingface.co/datasets/edinburghcstr/ami/resolve/main/ihm/test-00001-of-00004.parquet | `07a2b1c407cf36bc1e66c1362b0248ed32c897edc2a116549d1dc6b456dc2325` |
| `data/ami-ihm-utt/test-00002.parquet` | https://huggingface.co/datasets/edinburghcstr/ami/resolve/main/ihm/test-00002-of-00004.parquet | `83cde21e55fc884295585327b0ee334cba47ad53bdb787dd5f97437067aca5f8` |
| `data/ami-ihm-utt/test-00003.parquet` | https://huggingface.co/datasets/edinburghcstr/ami/resolve/main/ihm/test-00003-of-00004.parquet | `3312bb79400ddef62d5a0097e124dfabe86a693b4643e7fef7d72a62588280d7` |
| `data/ami-sdm-full/test-00000.parquet` | https://huggingface.co/datasets/diarizers-community/ami/resolve/main/sdm/test-00000-of-00003.parquet | `36f277c695a47e4f28b8f73060df611d89fa32deb0a095aca79330eb5d58249c` |
| `data/ami-sdm-full/test-00001.parquet` | https://huggingface.co/datasets/diarizers-community/ami/resolve/main/sdm/test-00001-of-00003.parquet | `dcc2f2ebc98e62ecd299c557cc754c222a799daee98e0a71466225da244ef56f` |
| `data/ami-sdm-full/test-00002.parquet` | https://huggingface.co/datasets/diarizers-community/ami/resolve/main/sdm/test-00002-of-00003.parquet | `871b177a5db00ab5df64149274c8f01832c9a26f944f65de446f7606501738a4` |
| `data/fleurs/en_us-test.parquet` | https://huggingface.co/datasets/google/fleurs/resolve/main/parquet-data/en_us/test-00000-of-00001.parquet | `6428a4d04d3aac29e16b45e039bb1470a8bd7aa334cf92f7984c9c520d1f234d` |
| `data/fleurs/hi_in-test.parquet` | https://huggingface.co/datasets/google/fleurs/resolve/main/parquet-data/hi_in/test-00000-of-00001.parquet | `8a0be26c5584c1478233a6f47fb90275c713f72565327ea1da76c9f1cd5dd38b` |
| `data/mucs-hf/test-00000.parquet` | https://huggingface.co/datasets/dianavdavidson/MUCS-Hinglish/resolve/main/data/test-00000-of-00002.parquet | `4cd48e997261c0952fb31c2867c2a90cc80ae311a078b120fe38f0dcd1835a67` |
| `data/mucs/Hindi-English_test.tar.gz` | https://www.openslr.org/resources/104/Hindi-English_test.tar.gz | `93e358b3bf8233a897fcd353c1f4f98fdda6b8c01b7eed17a70c7dd26e984b37` |
| `models/tinyasr/en-es-it-pt.tzf.gz` | tinyasr @ pinned commit, `models/`en-es-it-pt.tzf.gz | `7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20` |
| `models/tinyasr/hi-mr-ur.tzf.gz` | tinyasr @ pinned commit, `models/`hi-mr-ur.tzf.gz | `5f537351717b1770462a9d5b5c073e02a8f861b7610afcf517f7b7127cff3840` |
| `models/tinyasr/silero_vad.onnx.gz` | tinyasr @ pinned commit, `models/`silero_vad.onnx.gz | `4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13` |
| `models/tinyasr/tinylid.bin.gz` | tinyasr @ pinned commit, `models/`tinylid.bin.gz | `3c5a84e8ef21c8245f07a9fe1f3ea2c0bf1366b2a2db7ecc26668d491ecf8e79` |
| `models/tinyasr/tinypar.tpar.gz` | tinyasr @ pinned commit, `models/`tinypar.tpar.gz | `e8b35212b43fd673de7fd86ced813fe44a2b126132a52b1c394d227e04917f4c` |
| `models/tinytranslate/core.ttpack.gz` | tinytranslate @ pinned commit, `models/`core.ttpack.gz | `3c018c6c600e34404f85a8b31a82ffb93d2373e8672c84a063d5e667d8221d07` |
| `models/tinytranslate/en.ttpack.gz` | tinytranslate @ pinned commit, `models/`en.ttpack.gz | `86a555b72fd433fd9e113449ac5d7ba07de886238d8c4177b2783f7f8fbda34b` |
| `models/tinytranslate/en_in.ttpack.gz` | tinytranslate @ pinned commit, `models/`en_in.ttpack.gz | `3fa24794a4f2da8e5e7b62ca816a629f4e8b86a402beae0d3a28f9256f1761f7` |
| `models/tinytranslate/en_out.ttpack.gz` | tinytranslate @ pinned commit, `models/`en_out.ttpack.gz | `ef7520183495692863a3308e9a60d87630ba10479b420b2e8e224f07fa6fc9a2` |
| `models/tinytranslate/hi.ttpack.gz` | tinytranslate @ pinned commit, `models/`hi.ttpack.gz | `361eda6c85e461f1bfb92988467b4af79526c21c15b31f29b456bb4264abce38` |
| `models/tinytranslate/hi_in.ttpack.gz` | tinytranslate @ pinned commit, `models/`hi_in.ttpack.gz | `82d1c8ff3802810100791722f37ef6d68ddb6c43486bc7a9a8928ecb3aa76ffa` |
| `models/tinytranslate/hi_out.ttpack.gz` | tinytranslate @ pinned commit, `models/`hi_out.ttpack.gz | `1d8919d12169eb0c711d9654441656276508a2814d582eda6029e57979e30a94` |
| `models/tinytranslate/models.json` | tinytranslate @ pinned commit, `models/`models.json | `dfd81010a7cd50f313a804b4db97b180924e8bbb1fa12b8d19492a5358c55f4e` |
