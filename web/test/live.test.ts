import { describe, expect, it } from "vitest"

import {
  initialLive,
  liveReducer,
  pageTitle,
  type LiveAction,
  type LiveState,
} from "@/lib/live"
import { rec, recorder } from "./fixtures"

const ev = (a: LiveAction) => a
const withItems = (s: LiveState = initialLive) =>
  liveReducer(s, {
    type: "library",
    items: [
      rec({ id: "old", createdAt: "2026-01-01T00:00:00Z" }),
      rec({ id: "new", createdAt: "2026-06-01T00:00:00Z" }),
    ],
  })

describe("liveReducer", () => {
  it("opens on hello with the state and permissions", () => {
    const s = liveReducer(
      initialLive,
      ev({
        type: "event",
        name: "hello",
        data: {
          state: recorder({ phase: "recording" }),
          permissions: {
            screen: "granted",
            microphone: "denied",
            camera: "unknown",
          },
        },
      })
    )
    expect(s.connection).toBe("open")
    expect(s.recorder?.phase).toBe("recording")
    expect(s.permissions?.microphone).toBe("denied")
  })

  it("sorts the library newest first", () => {
    expect(withItems().items!.map((r) => r.id)).toEqual(["new", "old"])
  })

  it("adds a new recording in date order and replaces a known one", () => {
    let s = withItems()
    s = liveReducer(s, {
      type: "event",
      name: "recording",
      data: rec({ id: "mid", createdAt: "2026-03-01T00:00:00Z" }),
    })
    expect(s.items!.map((r) => r.id)).toEqual(["new", "mid", "old"])
    s = liveReducer(s, {
      type: "event",
      name: "recording",
      data: rec({
        id: "mid",
        createdAt: "2026-03-01T00:00:00Z",
        title: "Renamed",
      }),
    })
    expect(s.items!.length).toBe(3)
    expect(s.items![1].title).toBe("Renamed")
  })

  it("ignores recordings before the library has loaded", () => {
    const s = liveReducer(initialLive, {
      type: "event",
      name: "recording",
      data: rec(),
    })
    expect(s.items).toBeNull()
  })

  it("moves progress for that item only, and keeps the state when nothing changes", () => {
    const s = withItems()
    const p = liveReducer(s, {
      type: "event",
      name: "progress",
      data: { id: "old", progress: 0.5 },
    })
    expect(p.items!.find((r) => r.id === "old")!.progress).toBe(0.5)
    expect(p.items!.find((r) => r.id === "new")).toBe(
      s.items!.find((r) => r.id === "new")
    )
    expect(
      liveReducer(s, {
        type: "event",
        name: "progress",
        data: { id: "gone", progress: 0.5 },
      })
    ).toBe(s)
  })

  it("drops removed items", () => {
    const s = liveReducer(withItems(), {
      type: "event",
      name: "removed",
      data: { id: "old" },
    })
    expect(s.items!.map((r) => r.id)).toEqual(["new"])
  })

  it("takes mic levels, and the level in a recording state", () => {
    let s = liveReducer(initialLive, {
      type: "event",
      name: "mic",
      data: { level: 0.4 },
    })
    expect(s.mic).toBe(0.4)
    s = liveReducer(s, {
      type: "event",
      name: "state",
      data: recorder({
        phase: "recording",
        mic: { level: 0.9, warning: null },
      }),
    })
    expect(s.mic).toBe(0.9)
  })

  it("marks the connection lost and takes settings and permissions", () => {
    let s = liveReducer(initialLive, { type: "connection", value: "lost" })
    expect(s.connection).toBe("lost")
    s = liveReducer(s, {
      type: "event",
      name: "permissions",
      data: { screen: "granted", microphone: "granted", camera: "granted" },
    })
    expect(s.permissions?.camera).toBe("granted")
  })
})

describe("pageTitle", () => {
  it("puts the recording state first", () => {
    expect(pageTitle(recorder(), "Library")).toBe("Library · MacRec")
    expect(
      pageTitle(
        recorder({ phase: "recording", elapsedText: "04:07" }),
        "Library"
      )
    ).toBe("● 04:07 · Library · MacRec")
    expect(
      pageTitle(recorder({ phase: "paused", elapsedText: "1:04:07" }), "")
    ).toBe("❚❚ 1:04:07 · MacRec")
    expect(
      pageTitle(recorder({ phase: "countdown", countdown: 2 }), "Library")
    ).toBe("Starting in 2… · Library · MacRec")
    expect(pageTitle(null, "Audio settings")).toBe("Audio settings · MacRec")
  })
})
