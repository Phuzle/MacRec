import * as React from "react"
import { act, render, screen, waitFor, within } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"

import { JobPanel } from "@/components/job-progress"
import { ShortcutInput } from "@/components/shortcut-input"
import { TranscriptPanel } from "@/components/transcript-panel"
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group"
import { TooltipProvider } from "@/components/ui/tooltip"
import { setFetch, type Recording, type Transcript } from "@/lib/api"
import { scrollBehavior } from "@/lib/motion"
import { navigate } from "@/lib/router"
import { LiveProvider, type SourceFactory } from "@/lib/use-live"
import { SettingsPage } from "@/pages/settings"
import { defaultSettings } from "../dev/fixtures"
import { rec, recorder } from "./fixtures"

function reducedMotion(on: boolean) {
  vi.spyOn(window, "matchMedia").mockImplementation(
    (query: string) =>
      ({
        matches: on && query.includes("reduce"),
        media: query,
        addEventListener() {},
        removeEventListener() {},
      }) as unknown as MediaQueryList
  )
}

beforeEach(() => {
  vi.spyOn(window, "scrollTo").mockImplementation(() => {})
})
afterEach(() => {
  Reflect.deleteProperty(document, "startViewTransition")
  vi.restoreAllMocks()
})

describe("the job panel on a recording's page", () => {
  const exporting = rec({ status: "processing", progress: 0.6 })

  it("turns its spinner into a check when the export ends, then goes", async () => {
    const panel = (r: Recording) => (
      <JobPanel
        recording={r}
        label="Exporting"
        progress={r.progress}
        onCancel={() => {}}
      />
    )
    const { rerender, container } = render(panel(exporting))
    expect(screen.getByText("Exporting")).toBeInTheDocument()
    expect(container.querySelector(".animate-spin")).toBeInTheDocument()

    rerender(panel(rec({ status: "processed", progress: 1 })))
    expect(screen.getByText("Exporting: done")).toBeInTheDocument()
    expect(screen.getByText("100%")).toBeInTheDocument()
    expect(within(screen.getByRole("status")).getByText("Done")).toBeVisible()
    expect(screen.getByRole("button", { name: /cancel/i })).toBeDisabled()
    await waitFor(
      () => expect(screen.queryByText(/Exporting/)).not.toBeInTheDocument(),
      { timeout: 3000 }
    )
  })

  it("shows no check when the export fails", async () => {
    const panel = (r: Recording) => (
      <JobPanel
        recording={r}
        label="Exporting"
        progress={r.progress}
        onCancel={() => {}}
      />
    )
    const { rerender } = render(panel(exporting))
    rerender(panel(rec({ status: "failed", progress: 0.6 })))
    expect(screen.queryByText("Exporting: done")).not.toBeInTheDocument()
    expect(screen.queryByRole("status")).not.toBeInTheDocument()
  })
})

describe("a single-choice toggle", () => {
  it("draws its sliding background in the chosen item only", async () => {
    function Pick() {
      const [v, setV] = React.useState("final")
      return (
        <ToggleGroup
          type="single"
          value={v}
          onValueChange={(x) => x && setV(x)}
          aria-label="Play"
        >
          <ToggleGroupItem value="final">Export</ToggleGroupItem>
          <ToggleGroupItem value="raw">Original capture</ToggleGroupItem>
        </ToggleGroup>
      )
    }
    const { container } = render(<Pick />)
    const backgrounds = () =>
      container.querySelectorAll(
        "[data-slot=toggle-group-item] > span[aria-hidden]"
      )
    expect(backgrounds()).toHaveLength(1)
    expect(screen.getByRole("radio", { name: "Export" })).toContainElement(
      backgrounds()[0] as HTMLElement
    )
    await userEvent.click(
      screen.getByRole("radio", { name: "Original capture" })
    )
    expect(backgrounds()).toHaveLength(1)
    expect(
      screen.getByRole("radio", { name: "Original capture" })
    ).toContainElement(backgrounds()[0] as HTMLElement)
  })
})

describe("the shortcut field", () => {
  it("pulses while it waits for keys, and stops when they come", async () => {
    const onChange = vi.fn()
    render(
      <ShortcutInput value="cmd+r" onChange={onChange} label="Start or stop" />
    )
    expect(screen.queryByTestId("listening")).not.toBeInTheDocument()
    await userEvent.click(screen.getByRole("button", { name: /Start or stop/ }))
    expect(screen.getByTestId("listening")).toBeInTheDocument()
    await userEvent.keyboard("{Escape}")
    expect(screen.queryByTestId("listening")).not.toBeInTheDocument()
  })
})

describe("transcript lines", () => {
  const segments = [
    { id: "s1", start: 1, end: 3, text: "Open the library." },
    { id: "s2", start: 4, end: 6, text: "Show the trim." },
  ].map((s) => ({
    ...s,
    speaker: "you" as const,
    language: "en-US",
    confidence: null,
    words: [],
  }))
  const t: Transcript = {
    engine: "apple",
    model: null,
    languages: ["en-US"],
    createdAt: "2026-12-27T10:00:00Z",
    edited: false,
    segments,
    exportKept: null,
  }
  const info = (status: "transcribing" | "done") => ({
    status,
    progress: status === "done" ? 1 : 0.5,
    error: null,
    languages: ["en-US"],
    segmentCount: status === "done" ? 2 : 0,
    engine: "apple",
  })
  beforeEach(() =>
    setFetch(async (url: string) =>
      url === "/api/library/r1/transcript"
        ? new Response(JSON.stringify(t))
        : new Response(JSON.stringify({ available: true, languages: [] }))
    )
  )
  const panel = (r: Recording) => (
    <TranscriptPanel
      recording={r}
      source="raw"
      time={0}
      onSeek={() => {}}
      onSaved={() => {}}
      defaultLanguage={null}
    />
  )
  const row = (text: string) => screen.getByDisplayValue(text).closest("li")

  it("rise in when the transcript is made while the page is open", async () => {
    const { rerender } = render(
      panel(rec({ hasRaw: true, transcript: info("transcribing") }))
    )
    rerender(panel(rec({ hasRaw: true, transcript: info("done") })))
    await screen.findByDisplayValue("Show the trim.")
    expect(row("Open the library.")).toHaveClass("motion-line-in")
    expect(row("Show the trim.")?.style.animationDelay).toBe("30ms")
    // Once: after it, nothing plays again.
    await waitFor(
      () => expect(row("Open the library.")).not.toHaveClass("motion-line-in"),
      { timeout: 3000 }
    )
  })

  it("just show when the transcript was there already", async () => {
    render(panel(rec({ hasRaw: true, transcript: info("done") })))
    await screen.findByDisplayValue("Show the trim.")
    expect(row("Open the library.")).not.toHaveClass("motion-line-in")
  })
})

describe("Settings", () => {
  function fakeSource() {
    const listeners = new Map<string, (e: Event) => void>()
    const factory: SourceFactory = () =>
      ({
        readyState: 1,
        onopen: null,
        onerror: null,
        addEventListener: (name: string, fn: (e: Event) => void) =>
          listeners.set(name, fn),
        close() {},
      }) as unknown as ReturnType<SourceFactory>
    const emit = (name: string, data: unknown) =>
      act(() =>
        listeners.get(name)?.(
          new MessageEvent(name, { data: JSON.stringify(data) })
        )
      )
    return { factory, emit }
  }

  function serve() {
    let s = defaultSettings()
    setFetch(async (url: string, init?: RequestInit) => {
      if (url === "/api/settings" && init?.method === "PATCH") {
        s = { ...s, ...JSON.parse(String(init.body)) }
        return new Response(JSON.stringify(s))
      }
      if (url === "/api/settings") return new Response(JSON.stringify(s))
      if (url === "/api/library")
        return new Response(JSON.stringify({ items: [] }))
      return new Response("{}")
    })
  }

  it("ticks “Saved” for a moment after a change", async () => {
    serve()
    const { factory, emit } = fakeSource()
    render(
      <TooltipProvider>
        <LiveProvider factory={factory}>
          <SettingsPage section="recording" />
        </LiveProvider>
      </TooltipProvider>
    )
    emit("hello", {
      state: recorder(),
      permissions: {
        screen: "granted",
        microphone: "granted",
        camera: "granted",
      },
    })
    const toggle = await screen.findByRole("switch", {
      name: "Show the pointer",
    })
    expect(screen.queryByText("Saved")).not.toBeInTheDocument()
    await userEvent.click(toggle)
    expect(await screen.findByText("Saved")).toBeInTheDocument()
    await waitFor(
      () => expect(screen.queryByText("Saved")).not.toBeInTheDocument(),
      { timeout: 3000 }
    )
  })

  it("moves between sections without a page transition", () => {
    const start = vi.fn((update: () => void) => {
      update()
      return { finished: Promise.resolve() }
    })
    Object.defineProperty(document, "startViewTransition", {
      value: start,
      configurable: true,
    })
    reducedMotion(false)
    window.history.replaceState(null, "", "/settings/recording")
    window.dispatchEvent(new PopStateEvent("popstate"))
    act(() => navigate("/settings/audio"))
    expect(start).not.toHaveBeenCalled()
    act(() => navigate("/"))
    expect(start).toHaveBeenCalledOnce()
  })
})

describe("reduced motion", () => {
  it("scrolls into view at once instead of smoothly", () => {
    reducedMotion(false)
    expect(scrollBehavior()).toBe("smooth")
    reducedMotion(true)
    expect(scrollBehavior()).toBe("auto")
  })
})
