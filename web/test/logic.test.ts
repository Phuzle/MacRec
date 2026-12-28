import { describe, expect, it } from "vitest"

import { setupGaps } from "@/components/setup-banner"
import type { Permissions, Settings } from "@/lib/api"
import { bytes, duration, shortcutFrom, shortcutKeys, when } from "@/lib/format"
import { asFilter, counts, matchesSearch, status, visible } from "@/lib/library"
import { playbackSpot } from "@/lib/player"
import { routeFor } from "@/lib/router"
import { closest, frameTimes, isWhole, moveHandle, toSave } from "@/lib/trim"
import { rec } from "./fixtures"

describe("format", () => {
  it("writes durations and sizes", () => {
    expect(duration(7)).toBe("0:07")
    expect(duration(247)).toBe("4:07")
    expect(duration(3847)).toBe("1:04:07")
    expect(bytes(0)).toBe("0 bytes")
    expect(bytes(12_300_000)).toBe("12.3 MB")
    expect(bytes(3_910_000_000)).toBe("3.9 GB")
    expect(bytes(212_000_000)).toBe("212 MB")
  })
  it("says today and yesterday", () => {
    const now = new Date("2026-12-27T15:00:00")
    expect(when(new Date("2026-12-27T09:05:00").toISOString(), now)).toMatch(
      /^Today /
    )
    expect(when(new Date("2026-12-26T09:05:00").toISOString(), now)).toMatch(
      /^Yesterday /
    )
  })
  it("reads and writes shortcuts", () => {
    expect(shortcutKeys("cmd+shift+r")).toEqual(["⇧", "⌘", "R"])
    expect(shortcutKeys("cmd+shift+opt+ctrl+f5")).toEqual([
      "⌃",
      "⌥",
      "⇧",
      "⌘",
      "F5",
    ])
    const press = {
      key: "r",
      code: "KeyR",
      metaKey: true,
      shiftKey: true,
      altKey: false,
      ctrlKey: false,
    }
    expect(shortcutFrom(press)).toBe("cmd+shift+r")
    expect(
      shortcutFrom({ ...press, metaKey: false, shiftKey: true })
    ).toBeNull()
    expect(
      shortcutFrom({ ...press, key: "Shift", code: "ShiftLeft" })
    ).toBeNull()
    // Canonical order whatever is held, and the key by position, not by the
    // character it types (⌥ and ⇧ change that).
    expect(
      shortcutFrom({ ...press, key: "®", ctrlKey: true, altKey: true })
    ).toBe("cmd+shift+opt+ctrl+r")
    expect(shortcutFrom({ ...press, key: "_", code: "Minus" })).toBe(
      "cmd+shift+-"
    )
    expect(shortcutFrom({ ...press, key: "|", code: "Backslash" })).toBe(
      "cmd+shift+\\"
    )
    expect(shortcutFrom({ ...press, key: "F12", code: "F12" })).toBe(
      "cmd+shift+f12"
    )
    // Keys the app can't register.
    expect(
      shortcutFrom({ ...press, key: "ArrowUp", code: "ArrowUp" })
    ).toBeNull()
    expect(shortcutFrom({ ...press, key: "F13", code: "F13" })).toBeNull()
  })
})

describe("library filters", () => {
  const items = [
    rec({ id: "a", title: "Weekly sync", status: "failed" }),
    rec({
      id: "b",
      title: "Démo for Acme",
      starred: true,
      links: { s3: "https://x" },
    }),
    rec({ id: "c", title: "Notes", note: "echo removed" }),
  ]
  it("filters and counts", () => {
    expect(counts(items)).toEqual({
      all: 3,
      starred: 1,
      uploaded: 1,
      failed: 1,
    })
    expect(visible(items, "failed", "").map((r) => r.id)).toEqual(["a"])
    expect(visible(items, "all", "demo acme").map((r) => r.id)).toEqual(["b"])
    expect(asFilter("nope")).toBe("all")
  })
  it("searches the note and ignores accents", () => {
    expect(matchesSearch(items[2], "ECHO")).toBe(true)
    expect(matchesSearch(items[1], "demo")).toBe(true)
  })
  it("names each status", () => {
    expect(status(rec({ status: "failed" }))).toEqual({
      label: "Failed",
      tone: "bad",
    })
    expect(status(rec({ status: "uploaded", cloudOnly: true })).label).toBe(
      "In the cloud"
    )
    expect(status(rec({ status: "processing" })).tone).toBe("busy")
  })
})

describe("trim", () => {
  it("keeps the handles apart and inside", () => {
    const t = { start: 10, end: 20 }
    expect(moveHandle(t, "start", 25, 60)).toEqual({ start: 19.5, end: 20 })
    expect(moveHandle(t, "start", -3, 60)).toEqual({ start: 0, end: 20 })
    expect(moveHandle(t, "end", 99, 60)).toEqual({ start: 10, end: 60 })
    expect(moveHandle(t, "end", 5, 60)).toEqual({ start: 10, end: 10.5 })
  })
  it("saves null when it keeps everything", () => {
    expect(isWhole({ start: 0, end: 60 }, 60)).toBe(true)
    expect(toSave({ start: 0.01, end: 59.99 }, 60)).toBeNull()
    expect(toSave({ start: 4.46, end: 30 }, 60)).toEqual({
      start: 4.5,
      end: 30,
    })
  })
  it("picks the nearer handle and spreads frames", () => {
    expect(closest({ start: 10, end: 20 }, 12)).toBe("start")
    expect(closest({ start: 10, end: 20 }, 19)).toBe("end")
    expect(frameTimes(10, 5)).toEqual([1, 3, 5, 7, 9])
    expect(frameTimes(0, 5)).toEqual([])
  })
})

describe("routes", () => {
  it("knows every page", () => {
    expect(routeFor("/")).toEqual({ page: "library" })
    expect(routeFor("/recordings/abc%20d")).toEqual({
      page: "recording",
      id: "abc d",
    })
    expect(routeFor("/settings")).toEqual({
      page: "settings",
      section: "recording",
    })
    expect(routeFor("/settings/auto-zoom/")).toEqual({
      page: "settings",
      section: "auto-zoom",
    })
    expect(routeFor("/settings/nope")).toEqual({ page: "missing" })
    expect(routeFor("/welcome")).toEqual({ page: "welcome" })
  })
})

describe("setup banner", () => {
  const granted = {
    screen: "granted",
    microphone: "granted",
    camera: "unknown",
  } as Permissions
  const s = (patch: Partial<Settings>) =>
    ({ onboarded: true, recordMic: true, ...patch }) as Settings

  it("stays away once setup is done", () => {
    expect(setupGaps(s({}), granted)).toBeNull()
    expect(setupGaps(null, granted)).toBeNull()
  })
  it("shows when the welcome steps were skipped", () => {
    expect(setupGaps(s({ onboarded: false }), granted)).toEqual([])
  })
  it("names the permissions still off; the mic only if it's used", () => {
    const off = {
      ...granted,
      screen: "denied",
      microphone: "denied",
    } as Permissions
    expect(setupGaps(s({}), off)).toEqual(["Screen Recording", "Microphone"])
    expect(setupGaps(s({ recordMic: false }), off)).toEqual([
      "Screen Recording",
    ])
  })
})

describe("playbackSpot", () => {
  it("keeps where a loaded video is", () => {
    expect(
      playbackSpot({ readyState: 4, currentTime: 2.4, paused: false }, "final")
    ).toEqual({ source: "final", time: 2.4, playing: true })
    expect(
      playbackSpot({ readyState: 1, currentTime: 5, paused: true }, "raw")
    ).toEqual({ source: "raw", time: 5, playing: false })
  })
  it("ignores the reset to 0 while a new address loads", () => {
    expect(
      playbackSpot({ readyState: 0, currentTime: 0, paused: true }, "final")
    ).toBeNull()
  })
})
