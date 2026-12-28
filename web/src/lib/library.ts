import { isTranscribing, type Recording } from "@/lib/api"

export const filters = ["all", "starred", "uploaded", "failed"] as const
export type Filter = (typeof filters)[number]

export const filterLabel: Record<Filter, string> = {
  all: "All",
  starred: "Starred",
  uploaded: "Uploaded",
  failed: "Failed",
}

export function asFilter(v: string | undefined): Filter {
  return (filters as readonly string[]).includes(v ?? "")
    ? (v as Filter)
    : "all"
}

export function matchesFilter(r: Recording, f: Filter) {
  switch (f) {
    case "all":
      return true
    case "starred":
      return r.starred
    case "uploaded":
      return Object.keys(r.links).length > 0
    case "failed":
      return r.status === "failed"
  }
}

// matchesSearch: every word of the query is in the title, the date or the
// note, case and accents ignored.
export function matchesSearch(r: Recording, q: string) {
  const words = fold(q).split(/\s+/).filter(Boolean)
  if (words.length === 0) return true
  const hay = fold(`${r.title} ${r.note ?? ""} ${r.createdAt.slice(0, 10)}`)
  return words.every((w) => hay.includes(w))
}

function fold(s: string) {
  return s
    .normalize("NFD")
    .replace(/\p{Diacritic}/gu, "")
    .toLowerCase()
}

// visible: the recordings the filter and the search keep. `said` holds the
// recordings whose transcript matched the search (from the app).
export function visible(
  items: Recording[],
  f: Filter,
  q: string,
  said?: ReadonlyMap<string, unknown>
) {
  return items.filter(
    (r) => matchesFilter(r, f) && (matchesSearch(r, q) || !!said?.has(r.id))
  )
}

export function counts(items: Recording[]): Record<Filter, number> {
  return {
    all: items.length,
    starred: items.filter((r) => matchesFilter(r, "starred")).length,
    uploaded: items.filter((r) => matchesFilter(r, "uploaded")).length,
    failed: items.filter((r) => matchesFilter(r, "failed")).length,
  }
}

export type Tone = "ok" | "warn" | "bad" | "busy" | "idle"

// status is a recording's state in words, and its colour.
export function status(r: Recording): { label: string; tone: Tone } {
  // A transcript runs after the export; its state shows until it's done.
  if (
    isTranscribing(r) &&
    !["processing", "uploading", "downloading"].includes(r.status)
  )
    return { label: "Transcribing", tone: "busy" }
  switch (r.status) {
    case "recorded":
      return { label: "Not exported", tone: "idle" }
    case "processing":
      return { label: "Exporting", tone: "busy" }
    case "processed":
      return { label: "Exported", tone: "ok" }
    case "uploading":
      return { label: "Uploading", tone: "busy" }
    case "uploaded":
      return { label: r.cloudOnly ? "In the cloud" : "Uploaded", tone: "ok" }
    case "downloading":
      return { label: "Downloading", tone: "busy" }
    case "failed":
      return { label: "Failed", tone: "bad" }
  }
}

// plainError keeps the sentence for people and drops ffmpeg's own words
// into the log, where they are in full.
export function plainError(e: string | null) {
  if (!e) return "Something went wrong while exporting. The log says what."
  const cut = e.indexOf(" (ffmpeg:")
  const head = cut > 0 ? e.slice(0, cut) + "." : e
  const nan = /nan|inf/i.test(e)
    ? " This happens with RNNoise on some recordings: try Retry without RNNoise."
    : ""
  return head.replace(/\.\.$/, ".") + nan
}
