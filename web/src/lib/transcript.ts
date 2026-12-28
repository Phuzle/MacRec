import type { Segment, Speaker, Transcript } from "@/lib/api"

// Transcript times are seconds of the raw capture. The export may be trimmed
// and have silences cut: its time is the kept parts laid end to end.
export type Kept = { start: number; end: number }[]

// toRaw: where a moment of the export comes from in the raw capture.
export function toRaw(kept: Kept | null, t: number): number {
  if (!kept?.length) return t
  let offset = 0
  for (const k of kept) {
    const len = k.end - k.start
    if (t <= offset + len) return k.start + Math.max(0, t - offset)
    offset += len
  }
  return kept[kept.length - 1].end
}

// toPlayer: where a raw moment is in the export, or the start of the next
// kept part when it was cut (so a click on a cut line lands just after it).
export function toPlayer(kept: Kept | null, t: number): number {
  if (!kept?.length) return t
  let offset = 0
  for (const k of kept) {
    if (t < k.start) return offset
    if (t <= k.end) return offset + (t - k.start)
    offset += k.end - k.start
  }
  return offset
}

// isCut: the segment didn't make it into the export at all.
export function isCut(kept: Kept | null, s: Pick<Segment, "start" | "end">) {
  if (!kept?.length) return false
  return !kept.some(
    (k) => Math.min(s.end, k.end) - Math.max(s.start, k.start) > 0.01
  )
}

// activeIndex: the segment being said at raw time t (the last one that has
// started, while it lasts), or -1.
export function activeIndex(segments: Segment[], t: number) {
  let found = -1
  for (let i = 0; i < segments.length; i++) {
    const s = segments[i]
    if (s.start > t) break
    if (t <= s.end + 0.25) found = i
  }
  return found
}

// withParam adds a query parameter to an address that may already have some
// (the app versions the captions address: "…/transcript.vtt?v=…").
export function withParam(url: string, key: string, value: string) {
  return `${url}${url.includes("?") ? "&" : "?"}${key}=${encodeURIComponent(value)}`
}

export function fold(s: string) {
  return s
    .normalize("NFD")
    .replace(/\p{Diacritic}/gu, "")
    .toLowerCase()
}

// matches: every word of the query is in the segment's text.
export function matches(s: Pick<Segment, "text">, q: string) {
  const words = fold(q).split(/\s+/).filter(Boolean)
  if (!words.length) return true
  const hay = fold(s.text)
  return words.every((w) => hay.includes(w))
}

export const speakerLabel: Record<Speaker, string> = {
  you: "You",
  others: "Others",
}

// Draft edits, by segment id.
export type Edits = Record<string, { text?: string; speaker?: Speaker }>

export function applyEdits(t: Transcript, edits: Edits) {
  return t.segments.map((s) => ({ ...s, ...edits[s.id] }))
}

// changed: the edits that differ from the saved transcript.
export function changed(t: Transcript, edits: Edits) {
  return t.segments.some((s) => {
    const e = edits[s.id]
    if (!e) return false
    return (
      (e.text !== undefined && e.text.trim() !== s.text) ||
      (e.speaker !== undefined && e.speaker !== s.speaker)
    )
  })
}

// plainText: the transcript as text to copy, one line per segment, with who
// spoke when both did.
export function plainText(segments: Pick<Segment, "text" | "speaker">[]) {
  const both = new Set(segments.map((s) => s.speaker)).size > 1
  return segments
    .map((s) => (both ? `${speakerLabel[s.speaker]}: ${s.text}` : s.text))
    .join("\n")
}
