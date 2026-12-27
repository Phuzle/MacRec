// The trim editor's arithmetic: positions in seconds, kept apart by a
// minimum length and inside the recording.

import type { Trim } from "@/lib/api"

export const minLength = 0.5

export function clamp(v: number, lo: number, hi: number) {
  return Math.min(hi, Math.max(lo, v))
}

// moveHandle moves one handle to `to`, keeping the other where it is.
export function moveHandle(
  t: Trim,
  which: "start" | "end",
  to: number,
  duration: number
): Trim {
  const gap = Math.min(minLength, duration)
  if (which === "start")
    return { start: round(clamp(to, 0, t.end - gap)), end: t.end }
  return { start: t.start, end: round(clamp(to, t.start + gap, duration)) }
}

// fromFraction: a pointer's place along the scrubber, 0...1, in seconds.
export function fromFraction(f: number, duration: number) {
  return clamp(f, 0, 1) * duration
}

export function fraction(seconds: number, duration: number) {
  return duration > 0 ? clamp(seconds / duration, 0, 1) : 0
}

// closest picks the handle nearer to a click on the track.
export function closest(t: Trim, at: number): "start" | "end" {
  return Math.abs(at - t.start) <= Math.abs(at - t.end) ? "start" : "end"
}

// isWhole: the trim keeps all of it, so there is nothing to save.
export function isWhole(t: Trim, duration: number) {
  return t.start <= 0.05 && t.end >= duration - 0.05
}

// toSave is the trim the API gets: null when it keeps everything.
export function toSave(t: Trim, duration: number): Trim | null {
  return isWhole(t, duration)
    ? null
    : { start: round(t.start), end: round(t.end) }
}

function round(v: number) {
  return Math.round(v * 10) / 10
}

// frameTimes: where the filmstrip takes its n frames, the middle of each slot.
export function frameTimes(duration: number, n: number) {
  if (!(duration > 0) || n <= 0) return []
  return Array.from({ length: n }, (_, i) => ((i + 0.5) / n) * duration)
}
