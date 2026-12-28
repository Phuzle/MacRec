import { render, screen, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it, vi } from "vitest"

import { TranscriptPanel } from "@/components/transcript-panel"
import { setFetch, type Segment, type Transcript } from "@/lib/api"
import { status, visible } from "@/lib/library"
import {
  activeIndex,
  changed,
  isCut,
  matches,
  plainText,
  toPlayer,
  toRaw,
  withParam,
} from "@/lib/transcript"
import { rec } from "./fixtures"

const seg = (
  id: string,
  start: number,
  end: number,
  text: string,
  speaker: Segment["speaker"] = "you"
): Segment => ({
  id,
  start,
  end,
  text,
  speaker,
  language: "en-US",
  confidence: null,
  words: [],
})

const transcript = (over: Partial<Transcript> = {}): Transcript => ({
  engine: "apple",
  model: null,
  languages: ["en-US"],
  createdAt: "2026-12-27T10:00:00Z",
  edited: false,
  segments: [
    seg("s1", 1, 3, "Open the library."),
    seg("s2", 4, 6, "Can you show the trim?", "others"),
    seg("s3", 12, 14, "Now save and export."),
  ],
  exportKept: null,
  ...over,
})

describe("transcript times", () => {
  // Kept 2–5 and 8–10 of the raw capture: export 0–3 then 3–5.
  const kept = [
    { start: 2, end: 5 },
    { start: 8, end: 10 },
  ]
  it("maps the export's time to the raw capture's and back", () => {
    expect(toRaw(kept, 0)).toBe(2)
    expect(toRaw(kept, 4)).toBe(9)
    expect(toRaw(kept, 99)).toBe(10)
    expect(toPlayer(kept, 4.5)).toBe(2.5)
    expect(toPlayer(kept, 6)).toBe(3)
    expect(toPlayer(kept, 1)).toBe(0)
    expect(toRaw(null, 7)).toBe(7)
    expect(toPlayer(null, 7)).toBe(7)
  })

  it("knows a cut line and the line being said", () => {
    expect(isCut(kept, { start: 5.5, end: 7 })).toBe(true)
    expect(isCut(kept, { start: 4, end: 9 })).toBe(false)
    expect(isCut(null, { start: 0, end: 1 })).toBe(false)
    const t = transcript()
    expect(activeIndex(t.segments, 0.5)).toBe(-1)
    expect(activeIndex(t.segments, 2)).toBe(0)
    expect(activeIndex(t.segments, 5)).toBe(1)
    expect(activeIndex(t.segments, 9)).toBe(-1)
  })

  it("searches, notices edits and copies with speakers", () => {
    expect(matches({ text: "Réglages ouverts" }, "reglages")).toBe(true)
    expect(matches({ text: "abc" }, "abc xyz")).toBe(false)
    const t = transcript()
    expect(changed(t, { s1: { text: "Open the library. " } })).toBe(false)
    expect(changed(t, { s1: { speaker: "others" } })).toBe(true)
    expect(plainText(t.segments.slice(0, 2))).toBe(
      "You: Open the library.\nOthers: Can you show the trim?"
    )
    expect(plainText([t.segments[0]])).toBe("Open the library.")
  })
})

describe("addresses", () => {
  it("adds a parameter to an address with or without a query", () => {
    expect(withParam("/a.vtt?v=1-2", "media", "final")).toBe(
      "/a.vtt?v=1-2&media=final"
    )
    expect(withParam("/a.vtt", "media", "raw")).toBe("/a.vtt?media=raw")
  })
})

describe("library", () => {
  it("shows Transcribing, and finds recordings by what was said", () => {
    const r = rec({
      status: "processed",
      transcript: {
        status: "transcribing",
        progress: 0.3,
        error: null,
        languages: [],
        segmentCount: 0,
        engine: "apple",
      },
    })
    expect(status(r)).toEqual({ label: "Transcribing", tone: "busy" })
    const a = rec({ id: "a", title: "Alpha" })
    const b = rec({ id: "b", title: "Beta" })
    expect(visible([a, b], "all", "trim", new Map([["b", {}]]))).toEqual([b])
    expect(visible([a, b], "all", "alpha")).toEqual([a])
  })
})

describe("TranscriptPanel", () => {
  const done = rec({
    hasRaw: true,
    transcript: {
      status: "done",
      progress: 1,
      error: null,
      languages: ["en-US"],
      segmentCount: 3,
      engine: "apple",
    },
    media: { ...rec().media, captions: "/api/library/r1/transcript.vtt" },
  })

  function serve(t: Transcript) {
    const f = vi.fn(async (url: string, init?: RequestInit) => {
      if (url === "/api/transcription")
        return new Response(
          JSON.stringify({
            available: true,
            reason: null,
            automatic: "en-US",
            languages: [{ id: "en-US", name: "English", installed: true }],
          })
        )
      if (url === "/api/library/r1/transcript" && init?.method === "PUT") {
        const body = JSON.parse(String(init.body)) as { segments: Segment[] }
        return new Response(
          JSON.stringify({
            ...t,
            edited: true,
            segments: body.segments.map((s) => ({
              ...seg(s.id, 0, 1, ""),
              ...s,
            })),
          })
        )
      }
      if (url === "/api/library/r1/transcript")
        return new Response(JSON.stringify(t))
      return new Response("{}")
    })
    setFetch(f)
    return f
  }

  it("follows playback in export time, seeks, and saves an edit", async () => {
    // The export dropped the first two seconds: raw 4 s is export 2 s.
    const f = serve(transcript({ exportKept: [{ start: 2, end: 20 }] }))
    const onSeek = vi.fn()
    const onSaved = vi.fn()
    render(
      <TranscriptPanel
        recording={done}
        source="final"
        time={2.5}
        onSeek={onSeek}
        onSaved={onSaved}
        defaultLanguage={null}
      />
    )
    const line = await screen.findByLabelText("Line at 0:04")
    expect(line.closest("li")).toHaveAttribute("aria-current", "true")
    expect(screen.getByText(/3 lines/)).toBeInTheDocument()

    await userEvent.click(
      screen.getByRole("button", { name: "Play from 0:12" })
    )
    expect(onSeek).toHaveBeenCalledWith(10)

    await userEvent.clear(line)
    await userEvent.type(line, "Show me the trim handles.")
    await userEvent.click(
      screen.getByRole("button", { name: "Others: change who spoke" })
    )
    await userEvent.click(
      screen.getByRole("button", { name: "Save transcript" })
    )
    await waitFor(() => expect(onSaved).toHaveBeenCalled())
    const put = f.mock.calls.find(([, i]) => i?.method === "PUT")
    const sent = JSON.parse(String(put?.[1]?.body)) as { segments: Segment[] }
    expect(sent.segments[1]).toEqual({
      id: "s2",
      start: 4,
      end: 6,
      text: "Show me the trim handles.",
      speaker: "you",
    })
  })

  it("filters lines by the search", async () => {
    serve(transcript())
    render(
      <TranscriptPanel
        recording={done}
        source="raw"
        time={0}
        onSeek={() => {}}
        onSaved={() => {}}
        defaultLanguage={null}
      />
    )
    await screen.findByLabelText("Line at 0:01")
    await userEvent.type(
      screen.getByRole("searchbox", { name: "Search the transcript" }),
      "export"
    )
    expect(screen.queryByLabelText("Line at 0:01")).not.toBeInTheDocument()
    expect(screen.getByLabelText("Line at 0:12")).toBeInTheDocument()
  })

  it("offers to transcribe a recording that has none", async () => {
    const f = serve(transcript())
    render(
      <TranscriptPanel
        recording={rec({ hasRaw: true, transcript: null })}
        source="raw"
        time={0}
        onSeek={() => {}}
        onSaved={() => {}}
        defaultLanguage={null}
      />
    )
    await userEvent.click(
      await screen.findByRole("button", { name: "Transcribe" })
    )
    expect(f).toHaveBeenCalledWith(
      "/api/library/r1/transcript",
      expect.objectContaining({ method: "POST" })
    )
  })

  it("says when an old export's cut map is unknown", async () => {
    serve(transcript({ exportKept: null }))
    render(
      <TranscriptPanel
        recording={{ ...done, hasFinal: true }}
        source="final"
        time={0}
        onSeek={() => {}}
        onSaved={() => {}}
        defaultLanguage={null}
      />
    )
    expect(
      await screen.findByText(/Export again to line the transcript/)
    ).toBeInTheDocument()
  })
})
