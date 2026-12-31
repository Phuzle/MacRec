#!/bin/bash
# Spike (measure only): runs every bench over the data that make_scenarios.py and make_langdata.py built.
#
#   scripts/spike/run-all.sh <spike dir> [speakers|lang|translate|live]...
#
# <spike dir> holds scenarios/, lang/ and models/{tinyasr,tinytranslate}; logs and results go to <spike dir>/out.
# Needs `swift build` (and scripts/vendor-tiny.sh for tinyasr / tinytranslate) first.
set -uo pipefail
R=${1:?usage: run-all.sh <spike dir> [parts]}; shift
PARTS=${*:-speakers lang translate live}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BIN=$ROOT/.build/debug/MacRec
O=$R/out; L=$O/logs; mkdir -p "$L" "$R/bin"
S=$R/scenarios; G=$R/lang
quiet() { grep -v -E '^\[(Profiling|[0-9]{2}:)' ; }   # FluidAudio's debug log lines

# Apple's TranslationSession(installedSource:) only works headless in a binary stamped with the macOS 26+ SDK;
# SwiftPM stamps the deployment target (15.0). A re-stamped copy, for the translation bench only.
SDK=$(xcrun --show-sdk-version)
xcrun vtool -set-build-version macos 15.0 "$SDK" -replace -output "$R/bin/MacRec" "$BIN" 2>/dev/null && codesign -s - -f "$R/bin/MacRec" 2>/dev/null
TBIN=$R/bin/MacRec

spk() { # spk <name> <args...>
  local n=$1; shift
  echo "== speakers $n"; "$BIN" --speaker-bench "$@" --name "$n" --out "$O" 2>&1 | quiet > "$L/speakers-$n.txt"; tail -3 "$L/speakers-$n.txt"
}
two() { # two <scenario>: mic + system, and mic + system-opus
  local d=$S/$1
  spk "$1" --mic "$d/mic.wav" --mic-rttm "$d/mic.rttm" --system "$d/system.wav" --system-rttm "$d/system.rttm"
  spk "$1-opus" --mic "$d/mic.wav" --mic-rttm "$d/mic.rttm" --system "$d/system-opus.wav" --system-rttm "$d/system-opus.rttm"
}

for part in $PARTS; do case $part in
speakers)
  two 1-call
  two 2-call4
  two 3-shared-mic
  spk 4-room --mic "$S/4-room/mic.wav" --mic-rttm "$S/4-room/mic.rttm" --no-live
  two 6-echo
  for v in "" "-opus"; do   # 5: the same people in a later meeting (recording 2) against 2-call4 (recording 1)
    a=$S/2-call4; b=$S/5-call4-later
    spk "5-again$v" --mic "$a/mic.wav" --mic-rttm "$a/mic.rttm" --system "$a/system$v.wav" --system-rttm "$a/system$v.rttm" \
      --mic2 "$b/mic.wav" --mic2-rttm "$b/mic.rttm" --system2 "$b/system$v.wav" --system2-rttm "$b/system$v.rttm" --no-live
  done
  ;;
lang)
  for t in diar ref; do
    echo "== lang $t"
    "$BIN" --lang-bench --mic "$G/meeting.wav" --ref "$G/meeting.ref.tsv" --turns $t --models "$R/models/tinyasr" \
      --name "meeting-$t" --out "$O" 2>&1 | quiet > "$L/lang-$t.txt"; tail -12 "$L/lang-$t.txt"
  done
  ;;
translate)
  for p in hi-en en-hi; do
    echo "== translate $p"
    "$TBIN" --translate-bench --lines "$G/lines-$p.tsv" --pair $p --models "$R/models/tinytranslate" --out "$O" 2>&1 | quiet > "$L/translate-$p.txt"; tail -6 "$L/translate-$p.txt"
  done
  echo "== translate hinglish"
  "$TBIN" --translate-bench --lines "$G/lines-hinglish.tsv" --pair hi-en --models "$R/models/tinytranslate" --out "$O" 2>&1 | quiet > "$L/translate-hinglish.txt"; tail -6 "$L/translate-hinglish.txt"
  ;;
live)
  # Live captions alone, then with a translation every 3 s on the side (Apple, then tinytranslate), on 3 minutes of speech.
  clip=$G/meeting-3min.wav
  [ -f "$clip" ] || ffmpeg -y -hide_banner -loglevel error -i "$G/meeting.wav" -t 180 "$clip"
  echo "== captions alone"; "$BIN" --caption-bench "$clip" 2 2>&1 | quiet > "$L/live-captions-alone.txt"; tail -2 "$L/live-captions-alone.txt"
  for e in apple tiny-beam4; do
    echo "== captions + $e"
    "$TBIN" --translate-bench --lines "$G/lines-hi-en.tsv" --pair hi-en --models "$R/models/tinytranslate" --engines $e \
      --every 3 --for 175 --name "live-$e" --out "$O" 2>&1 | quiet > "$L/live-translate-$e.txt" &
    tp=$!
    "$BIN" --caption-bench "$clip" 2 2>&1 | quiet > "$L/live-captions-with-$e.txt"
    wait $tp
    tail -2 "$L/live-captions-with-$e.txt"; grep -E "^$e" "$L/live-translate-$e.txt"
  done
  ;;
esac; done
