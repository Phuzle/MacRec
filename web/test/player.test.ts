import { describe, expect, it } from "vitest"

import {
  busyElsewhere,
  controlKeeps,
  nextSpeed,
  playerKey,
} from "@/lib/player-keys"

describe("player keys", () => {
  it("maps the YouTube shortcuts", () => {
    expect(playerKey({ key: " " })).toEqual({ do: "toggle" })
    expect(playerKey({ key: "K" })).toEqual({ do: "toggle" })
    expect(playerKey({ key: "j" })).toEqual({ do: "seekBy", seconds: -10 })
    expect(playerKey({ key: "l" })).toEqual({ do: "seekBy", seconds: 10 })
    expect(playerKey({ key: "ArrowLeft" })).toEqual({
      do: "seekBy",
      seconds: -5,
    })
    expect(playerKey({ key: "ArrowRight" })).toEqual({
      do: "seekBy",
      seconds: 5,
    })
    expect(playerKey({ key: "ArrowUp" })).toEqual({ do: "volumeBy", by: 0.05 })
    expect(playerKey({ key: "7" })).toEqual({ do: "seekTo", part: 0.7 })
    expect(playerKey({ key: "End" })).toEqual({ do: "seekTo", part: 1 })
    expect(playerKey({ key: "," })).toEqual({ do: "frame", step: -1 })
    expect(playerKey({ key: ">" })).toEqual({ do: "speed", step: 1 })
    expect(playerKey({ key: "m" })).toEqual({ do: "mute" })
    expect(playerKey({ key: "f" })).toEqual({ do: "full" })
    expect(playerKey({ key: "c" })).toEqual({ do: "captions" })
  })

  it("leaves shortcuts with ⌘, ⌃ or ⌥ and other keys alone", () => {
    expect(playerKey({ key: "f", metaKey: true })).toBeNull()
    expect(playerKey({ key: "l", ctrlKey: true })).toBeNull()
    expect(playerKey({ key: "x" })).toBeNull()
    expect(playerKey({ key: "Escape" })).toBeNull()
  })

  it("steps the speed within its list", () => {
    expect(nextSpeed(1, 1)).toBe(1.25)
    expect(nextSpeed(1, -1)).toBe(0.75)
    expect(nextSpeed(2, 1)).toBe(2)
    expect(nextSpeed(0.25, -1)).toBe(0.25)
    expect(nextSpeed(1.1, 1)).toBe(1.25)
  })

  it("lets focused controls keep their own keys", () => {
    document.body.innerHTML = `
      <div role="slider" id="s"></div><button id="b"></button>
      <input id="i" /><div id="d"></div>`
    const el = (id: string) => document.getElementById(id)!
    expect(controlKeeps("ArrowLeft", el("s"))).toBe(true)
    expect(controlKeeps(" ", el("s"))).toBe(false)
    expect(controlKeeps(" ", el("b"))).toBe(true)
    expect(controlKeeps("k", el("b"))).toBe(false)
    expect(busyElsewhere(el("i"))).toBe(true)
    expect(busyElsewhere(el("b"))).toBe(true)
    expect(busyElsewhere(el("d"))).toBe(false)
  })
})
