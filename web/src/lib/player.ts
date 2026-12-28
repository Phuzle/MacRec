// Where playback is, so the player can pick up there when the same video
// comes back at a new address (the export replaced after the subtitles went
// in). Changing a video's address first resets it to 0 and reports that
// (a timeupdate, paused) before the new file has loaded; that isn't a place
// to resume from, so it's ignored (null) and the last real spot is kept.

export type Spot = { source: string; time: number; playing: boolean }

const HAVE_METADATA = 1

export function playbackSpot(
  v: Pick<HTMLVideoElement, "readyState" | "currentTime" | "paused">,
  source: string
): Spot | null {
  if (v.readyState < HAVE_METADATA) return null
  return { source, time: v.currentTime, playing: !v.paused }
}
