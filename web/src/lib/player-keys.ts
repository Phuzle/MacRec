// The player's keyboard shortcuts, as on YouTube.

export type PlayerAction =
  | { do: "toggle" }
  | { do: "seekBy"; seconds: number }
  | { do: "seekTo"; part: number } // 0 … 1 of the length
  | { do: "frame"; step: 1 | -1 } // one frame, when paused
  | { do: "volumeBy"; by: number }
  | { do: "mute" }
  | { do: "full" }
  | { do: "captions" }
  | { do: "speed"; step: 1 | -1 }

// speeds the player offers; < and > step through them.
export const speeds = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2] as const

// nextSpeed: the speed one step up or down from `rate`, within `speeds`.
export function nextSpeed(rate: number, step: 1 | -1): number {
  if (step > 0) return speeds.find((s) => s > rate + 1e-9) ?? speeds.at(-1)!
  return [...speeds].reverse().find((s) => s < rate - 1e-9) ?? speeds[0]
}

// playerKey: what a key press does, or null for keys the player leaves alone.
export function playerKey(e: {
  key: string
  metaKey?: boolean
  ctrlKey?: boolean
  altKey?: boolean
}): PlayerAction | null {
  if (e.metaKey || e.ctrlKey || e.altKey) return null
  const k = e.key.length === 1 ? e.key.toLowerCase() : e.key
  switch (k) {
    case " ":
    case "k":
      return { do: "toggle" }
    case "j":
      return { do: "seekBy", seconds: -10 }
    case "l":
      return { do: "seekBy", seconds: 10 }
    case "ArrowLeft":
      return { do: "seekBy", seconds: -5 }
    case "ArrowRight":
      return { do: "seekBy", seconds: 5 }
    case "ArrowUp":
      return { do: "volumeBy", by: 0.05 }
    case "ArrowDown":
      return { do: "volumeBy", by: -0.05 }
    case "Home":
      return { do: "seekTo", part: 0 }
    case "End":
      return { do: "seekTo", part: 1 }
    case ",":
      return { do: "frame", step: -1 }
    case ".":
      return { do: "frame", step: 1 }
    case "<":
      return { do: "speed", step: -1 }
    case ">":
      return { do: "speed", step: 1 }
    case "m":
      return { do: "mute" }
    case "f":
      return { do: "full" }
    case "c":
      return { do: "captions" }
  }
  if (/^[0-9]$/.test(k)) return { do: "seekTo", part: Number(k) / 10 }
  return null
}

// Keys that a focused control uses itself: a slider's arrows, Home and End,
// and Space on a button.
export function controlKeeps(key: string, target: Element): boolean {
  if (target.closest("[role=slider]"))
    return /^(Arrow|Home$|End$|Page)/.test(key)
  if (target.closest("button,[role=menuitem],[role=menuitemradio]"))
    return key === " " || key === "Enter"
  return false
}

// Elsewhere on the page, the player takes keys only when nothing that types
// or acts on keys has the focus.
export function busyElsewhere(target: Element): boolean {
  return !!target.closest(
    "input,textarea,select,[contenteditable]:not([contenteditable=false]),button,a[href],[role=slider],[role=menu],[role=menuitem],[role=radio],[role=checkbox],[role=switch],[role=tab],[role=dialog],[role=alertdialog]"
  )
}
