import type { Disk } from "@/lib/api"
import { bytes } from "@/lib/format"

// diskText says how long the space lasts: at the recording's rate while
// recording, or at a guess for the next recording otherwise.
export function diskText(d: Disk, recording = false) {
  if (d.level === "full")
    return recording ? "The disk is almost full" : "Not enough space to record"
  // Under 5 GB with no rate yet (the first seconds of a recording).
  if (d.minutesLeft === null)
    return d.level === "ok" ? null : `${bytes(d.freeBytes)} free`
  const m = d.minutesLeft
  const left =
    m < 1
      ? "Less than a minute of space left"
      : `About ${m} minute${m === 1 ? "" : "s"} of space left`
  return recording ? left : `${left} at this display's rate`
}

export function diskTone(d: Disk | null | undefined) {
  if (!d || d.level === "ok") return null
  return d.level === "low" ? "warn" : "bad"
}

export const freeUpSpace = "/settings/storage?free=1"
