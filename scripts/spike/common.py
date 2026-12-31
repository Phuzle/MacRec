"""Shared helpers for the spike's data builders (measure only). Audio is 16 kHz mono float32."""
import io, subprocess, sys
import numpy as np
import soundfile as sf

SR = 16000

def decode(data: bytes) -> np.ndarray:
    """Any audio file's bytes -> 16 kHz mono float32."""
    try:
        x, sr = sf.read(io.BytesIO(data), dtype="float32", always_2d=True)
        x = x.mean(axis=1)
        if sr == SR:
            return x
    except Exception:
        pass
    p = subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", "pipe:0", "-ac", "1", "-ar", str(SR),
                        "-f", "f32le", "pipe:1"], input=data, capture_output=True, check=True)
    return np.frombuffer(p.stdout, dtype=np.float32).copy()

def write_wav(path, x: np.ndarray):
    sf.write(str(path), np.clip(x, -1, 1), SR, subtype="PCM_16")

def place(track: np.ndarray, x: np.ndarray, at: float) -> np.ndarray:
    """Adds x into track at `at` seconds, growing the track if needed."""
    i = int(round(at * SR))
    if i + len(x) > len(track):
        track = np.concatenate([track, np.zeros(i + len(x) - len(track), dtype=np.float32)])
    track[i:i + len(x)] += x
    return track

def write_rttm(path, name, turns):
    """turns: (start, end, speaker)."""
    with open(path, "w") as f:
        for s, e, spk in sorted(turns):
            f.write(f"SPEAKER {name} 1 {s:.3f} {e - s:.3f} <NA> <NA> {spk} <NA> <NA>\n")

def opus(src, dst, kbps=24):
    """A copy through Opus at `kbps`, decoded back to 16 kHz WAV (like call audio)."""
    ogg = str(dst) + ".ogg"
    subprocess.run(["ffmpeg", "-y", "-hide_banner", "-loglevel", "error", "-i", str(src), "-c:a", "libopus", "-b:a",
                    f"{kbps}k", "-application", "voip", ogg], check=True)
    subprocess.run(["ffmpeg", "-y", "-hide_banner", "-loglevel", "error", "-i", ogg, "-ac", "1", "-ar", str(SR),
                    "-c:a", "pcm_s16le", str(dst)], check=True)
    subprocess.run(["rm", "-f", ogg])

def die(msg):
    print(msg, file=sys.stderr); sys.exit(1)
