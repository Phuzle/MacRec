import * as React from "react"
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it, vi } from "vitest"

import { DeleteDialog } from "@/components/delete-dialog"
import { MicMeter } from "@/components/mic-meter"
import { RecordingBar } from "@/components/recording-bar"
import { RecordingCard, type CardActions } from "@/components/recording-card"
import { StatusChip } from "@/components/status-chip"
import { TrimEditor } from "@/components/trim-editor"
import { TooltipProvider } from "@/components/ui/tooltip"
import { setFetch, type Trim } from "@/lib/api"
import { LiveProvider, useLive, type SourceFactory } from "@/lib/use-live"
import { plainError } from "@/lib/library"
import { isBusy } from "@/lib/busy"
import { WelcomePage } from "@/pages/welcome"
import { useSettings } from "@/lib/use-settings"
import { rec, recorder } from "./fixtures"

function actions(): CardActions {
  return {
    copyLink: vi.fn(),
    reveal: vi.fn(),
    process: vi.fn(),
    upload: vi.fn(),
    star: vi.fn(),
    remove: vi.fn(),
  }
}

describe("RecordingCard", () => {
  it("shows the title, length, state and links to the recording", () => {
    render(
      <TooltipProvider>
        <RecordingCard
          recording={rec({
            title: "Sprint demo",
            duration: 412,
            status: "failed",
            error: "Processing failed.",
          })}
          actions={actions()}
          canUpload
        />
      </TooltipProvider>
    )
    expect(screen.getByRole("link", { name: "Sprint demo" })).toHaveAttribute(
      "href",
      "/recordings/r1"
    )
    expect(screen.getByText("6:52")).toBeInTheDocument()
    expect(screen.getByText("Failed")).toBeInTheDocument()
    expect(screen.getByText("Processing failed.")).toBeInTheDocument()
  })

  it("offers only the actions that fit, and runs them", async () => {
    const a = actions()
    const r = rec({ shareLink: "https://x", links: { s3: "https://x" } })
    render(
      <TooltipProvider>
        <RecordingCard recording={r} actions={a} canUpload />
      </TooltipProvider>
    )
    await userEvent.click(screen.getByRole("button", { name: "Copy link" }))
    await userEvent.click(screen.getByRole("button", { name: "Upload again" }))
    await userEvent.click(screen.getByRole("button", { name: "Delete…" }))
    await userEvent.click(screen.getByRole("button", { name: "Star Demo" }))
    expect(a.copyLink).toHaveBeenCalledWith(r)
    expect(a.upload).toHaveBeenCalledWith(r)
    expect(a.remove).toHaveBeenCalledWith(r)
    expect(a.star).toHaveBeenCalledWith(r)
  })

  it("hides Finder and export for a cloud-only recording, and shows progress while busy", () => {
    render(
      <TooltipProvider>
        <RecordingCard
          recording={rec({
            cloudOnly: true,
            hasRaw: false,
            hasFinal: false,
            status: "downloading",
            progress: 0.25,
            media: {
              final: null,
              raw: null,
              stream: "/s",
              thumb: null,
              log: null,
              captions: null,
            },
          })}
          actions={actions()}
          canUpload
        />
      </TooltipProvider>
    )
    expect(screen.queryByRole("button", { name: "Show in Finder" })).toBeNull()
    expect(screen.queryByRole("button", { name: /Export/ })).toBeNull()
    expect(screen.getByRole("progressbar")).toHaveAttribute(
      "aria-valuenow",
      "25"
    )
  })
})

describe("StatusChip", () => {
  it("says the percentage while busy", () => {
    render(
      <StatusChip recording={rec({ status: "uploading", progress: 0.42 })} />
    )
    expect(screen.getByText(/Uploading/)).toHaveTextContent("Uploading 42%")
  })
})

describe("DeleteDialog", () => {
  it("asks first, and passes on whether to delete the uploaded copies", async () => {
    const onConfirm = vi.fn()
    render(
      <DeleteDialog
        recording={rec({ title: "Talk", links: { drive: "https://d" } })}
        open
        onOpenChange={() => {}}
        onConfirm={onConfirm}
      />
    )
    expect(screen.getByRole("alertdialog")).toHaveTextContent("Delete “Talk”?")
    await userEvent.click(screen.getByRole("checkbox"))
    await userEvent.click(
      screen.getByRole("button", { name: "Delete everywhere" })
    )
    expect(onConfirm).toHaveBeenCalledWith(true)
  })

  it("keeps the cloud copies of a cloud-only recording unless asked", async () => {
    const onConfirm = vi.fn()
    render(
      <DeleteDialog
        recording={rec({ cloudOnly: true, links: { s3: "https://s" } })}
        open
        onOpenChange={() => {}}
        onConfirm={onConfirm}
      />
    )
    expect(screen.getByRole("alertdialog")).toHaveTextContent(
      "leaves the copies there"
    )
    expect(screen.getByRole("checkbox")).not.toBeChecked()
    await userEvent.click(screen.getByRole("button", { name: "Delete" }))
    expect(onConfirm).toHaveBeenCalledWith(false)
  })

  it("has no cloud choice for a recording that was never uploaded", async () => {
    const onConfirm = vi.fn()
    render(
      <DeleteDialog
        recording={rec()}
        open
        onOpenChange={() => {}}
        onConfirm={onConfirm}
      />
    )
    expect(screen.queryByRole("checkbox")).toBeNull()
    await userEvent.click(screen.getByRole("button", { name: "Delete" }))
    expect(onConfirm).toHaveBeenCalledWith(false)
  })
})

describe("TrimEditor", () => {
  function Harness({ onChange }: { onChange: (t: Trim) => void }) {
    const [t, setT] = React.useState<Trim>({ start: 0, end: 60 })
    return (
      <TrimEditor
        duration={60}
        value={t}
        src={null}
        onChange={(next) => {
          setT(next)
          onChange(next)
        }}
      />
    )
  }

  it("moves a handle with the keyboard and keeps them apart", () => {
    const onChange = vi.fn()
    render(<Harness onChange={onChange} />)
    const start = screen.getByRole("slider", { name: "Trim start" })
    const end = screen.getByRole("slider", { name: "Trim end" })
    fireEvent.keyDown(start, { key: "ArrowRight", shiftKey: true })
    expect(onChange).toHaveBeenLastCalledWith({ start: 1, end: 60 })
    fireEvent.keyDown(end, { key: "PageDown" })
    expect(onChange).toHaveBeenLastCalledWith({ start: 1, end: 50 })
    fireEvent.keyDown(start, { key: "End" })
    expect(onChange).toHaveBeenLastCalledWith({ start: 49.5, end: 50 })
    expect(start).toHaveAttribute("aria-valuenow", "49.5")
    expect(screen.getByText("0:00.5")).toBeInTheDocument()
  })
})

describe("RecordingBar", () => {
  it("is not there while idle", () => {
    const { container } = render(<RecordingBar state={recorder()} mic={0} />)
    expect(container).toBeEmptyDOMElement()
  })

  it("shows the timer, and Stop stops", async () => {
    const f = vi.fn(
      async () => new Response(JSON.stringify(recorder({ phase: "finishing" })))
    )
    setFetch(f)
    render(
      <RecordingBar
        state={recorder({
          phase: "recording",
          elapsed: 247,
          elapsedText: "04:07",
        })}
        mic={0.5}
      />
    )
    expect(screen.getByLabelText("Elapsed 04:07")).toHaveTextContent("04:07")
    await userEvent.click(screen.getByRole("button", { name: "Stop" }))
    expect(f).toHaveBeenCalledWith(
      "/api/record/stop",
      expect.objectContaining({ method: "POST" })
    )
  })

  it("can cancel the countdown", () => {
    render(
      <RecordingBar
        state={recorder({ phase: "countdown", countdown: 2 })}
        mic={0}
      />
    )
    expect(screen.getByText("Starting in 2…")).toBeInTheDocument()
    expect(screen.getByRole("button", { name: "Cancel" })).toBeInTheDocument()
  })
})

describe("MicMeter", () => {
  it("lights bars for the level", () => {
    render(<MicMeter level={0.5} bars={10} />)
    expect(screen.getByRole("meter")).toHaveAttribute("aria-valuenow", "50")
  })
})

describe("plainError", () => {
  it("keeps ffmpeg's words out and points to the fix for NaN", () => {
    const t = plainError(
      "Processing failed: the audio cleanup produced invalid audio (ffmpeg: [aac] Input contains (near) NaN/+-Inf)."
    )
    expect(t).not.toContain("[aac]")
    expect(t).toContain("Retry without RNNoise")
  })
})

// A fake EventSource: the test sends events through it.
function fakeSource() {
  const listeners = new Map<string, (e: Event) => void>()
  const src = {
    url: "",
    onopen: null as EventSource["onopen"],
    onerror: null as EventSource["onerror"],
    readyState: 1,
    opened: 0,
    addEventListener: (name: string, fn: (e: Event) => void) =>
      listeners.set(name, fn),
    close: vi.fn(),
  }
  const factory: SourceFactory = (url) => {
    src.url = url
    src.opened++
    src.readyState = 1
    return src as unknown as ReturnType<SourceFactory>
  }
  const emit = (name: string, data: unknown) =>
    act(() =>
      listeners.get(name)?.(
        new MessageEvent(name, { data: JSON.stringify(data) })
      )
    )
  return { src, factory, emit }
}

describe("LiveProvider", () => {
  it("follows the event stream and loads the library on hello", async () => {
    setFetch(async (url: string) => {
      if (url === "/api/library")
        return new Response(
          JSON.stringify({ items: [rec({ id: "a", title: "First" })] })
        )
      if (url === "/api/settings")
        return new Response(JSON.stringify({ onboarded: true }))
      return new Response("{}")
    })
    const { factory, emit, src } = fakeSource()
    function Probe() {
      const live = useLive()
      return (
        <div>
          <span data-testid="conn">{live.connection}</span>
          <span data-testid="phase">{live.recorder?.phase ?? "-"}</span>
          <span data-testid="titles">
            {live.items?.map((r) => `${r.title}:${r.progress}`).join(",") ??
              "-"}
          </span>
        </div>
      )
    }
    render(
      <LiveProvider factory={factory}>
        <Probe />
      </LiveProvider>
    )
    expect(src.url).toMatch(/^\/api\/events\?page=[\w-]+$/)
    expect(screen.getByTestId("conn")).toHaveTextContent("connecting")
    emit("hello", {
      state: recorder({ phase: "recording" }),
      permissions: {
        screen: "granted",
        microphone: "granted",
        camera: "unknown",
      },
    })
    expect(screen.getByTestId("conn")).toHaveTextContent("open")
    expect(screen.getByTestId("phase")).toHaveTextContent("recording")
    await waitFor(() =>
      expect(screen.getByTestId("titles")).toHaveTextContent("First:0")
    )
    emit("progress", { id: "a", progress: 0.5 })
    expect(screen.getByTestId("titles")).toHaveTextContent("First:0.5")
    emit("removed", { id: "a" })
    expect(screen.getByTestId("titles")).toHaveTextContent("")
    act(() =>
      src.onerror?.call(src as unknown as EventSource, new Event("error"))
    )
    expect(screen.getByTestId("conn")).toHaveTextContent("lost")
  })

  it("reads the settings again when Google sign-in finishes", async () => {
    const urls: string[] = []
    let connected = false
    setFetch(async (url: string) => {
      urls.push(url)
      if (url === "/api/library")
        return new Response(JSON.stringify({ items: [] }))
      if (url === "/api/settings")
        return new Response(
          JSON.stringify({ secrets: { driveConnected: connected } })
        )
      return new Response("{}")
    })
    const { factory, emit } = fakeSource()
    function Probe() {
      const live = useLive()
      return (
        <span data-testid="drive">
          {String(live.settings?.secrets.driveConnected ?? "-")}
        </span>
      )
    }
    render(
      <LiveProvider factory={factory}>
        <Probe />
      </LiveProvider>
    )
    connected = true
    emit("driveConnect", { ok: true, message: "Signed in." })
    await waitFor(() =>
      expect(screen.getByTestId("drive")).toHaveTextContent("true")
    )
    expect(urls.filter((u) => !u.startsWith("/api/pages/"))).toEqual([
      "/api/settings",
    ])
  })

  it("opens a new stream when the browser gives up on it (app restarted)", async () => {
    vi.useFakeTimers()
    try {
      const urls: string[] = []
      setFetch(async (url: string) => {
        urls.push(url)
        if (url === "/api/library")
          return new Response(JSON.stringify({ items: [] }))
        return new Response("{}")
      })
      const { factory, src } = fakeSource()
      render(
        <LiveProvider factory={factory}>
          <span />
        </LiveProvider>
      )
      expect(src.opened).toBe(1)
      // A dropped connection the browser retries itself: nothing to do.
      act(() =>
        src.onerror?.call(src as unknown as EventSource, new Event("error"))
      )
      await act(async () => vi.advanceTimersByTime(5000))
      expect(src.opened).toBe(1)
      // An error answer: the browser closes the stream for good.
      src.readyState = 2
      act(() =>
        src.onerror?.call(src as unknown as EventSource, new Event("error"))
      )
      expect(urls).toContain("/api/state")
      await act(async () => vi.advanceTimersByTime(1000))
      expect(src.opened).toBe(2)
    } finally {
      vi.useRealTimers()
    }
  })

  it("shows menu-bar pages here, but opens a new tab while busy", async () => {
    const calls: string[] = []
    setFetch(async (url: string, init?: RequestInit) => {
      calls.push(`${init?.method ?? "GET"} ${url} ${init?.body ?? ""}`.trim())
      if (url === "/api/library")
        return new Response(JSON.stringify({ items: [] }))
      if (init?.method === "PUT" || init?.method === "POST")
        return new Response(null, { status: 204 })
      return new Response("{}")
    })
    const { factory, emit } = fakeSource()
    window.history.replaceState(null, "", "/")
    render(
      <LiveProvider factory={factory}>
        <span />
      </LiveProvider>
    )
    await waitFor(() =>
      expect(
        calls.some((c) => /^PUT \/api\/pages\/[\w-]+ \{"busy":false\}$/.test(c))
      ).toBe(true)
    )
    emit("navigate", { path: "/settings", nonce: "n1" })
    expect(window.location.pathname).toBe("/settings")
    // Marked for a moment, so the app finds this tab; and answered.
    expect(window.location.hash).toBe("#macrec-n1")
    await waitFor(() =>
      expect(calls).toContain('POST /api/navigated {"nonce":"n1"}')
    )
    // A dialog opens: the app hears the tab is busy.
    const dialog = document.createElement("div")
    dialog.setAttribute("role", "dialog")
    document.body.appendChild(dialog)
    await waitFor(() =>
      expect(calls.some((c) => c.endsWith('{"busy":true}'))).toBe(true)
    )
    // A navigate that raced the report: open it in a new tab instead.
    emit("navigate", { path: "/", nonce: "n2" })
    expect(window.location.pathname).toBe("/settings")
    await waitFor(() => expect(calls).toContain('POST /api/open {"path":"/"}'))
    // Still answered: the app takes silence for a closed tab.
    expect(calls).toContain('POST /api/navigated {"nonce":"n2"}')
    dialog.remove()
  })
})

describe("WelcomePage test recording", () => {
  it("ends the test, and frees the tab, when the recording never starts", async () => {
    // The mic preview opens its own stream; jsdom has no EventSource.
    vi.stubGlobal(
      "EventSource",
      class {
        readyState = 1
        onopen = null
        onerror = null
        addEventListener() {}
        close() {}
      }
    )
    setFetch(async (url: string) => {
      if (url === "/api/library")
        return new Response(JSON.stringify({ items: [] }))
      if (url === "/api/settings")
        return new Response(
          JSON.stringify({ onboarded: false, shortcutRecord: "cmd+shift+r" })
        )
      if (url === "/api/about")
        return new Response(
          JSON.stringify({ ffmpeg: "/opt/homebrew/bin/ffmpeg" })
        )
      if (url === "/api/record/start")
        return new Response(JSON.stringify(recorder()))
      return new Response("{}")
    })
    const { factory, emit } = fakeSource()
    render(
      <TooltipProvider>
        <LiveProvider factory={factory}>
          <WelcomePage step="test" />
        </LiveProvider>
      </TooltipProvider>
    )
    emit("hello", {
      state: recorder(),
      permissions: {
        screen: "granted",
        microphone: "granted",
        camera: "unknown",
      },
    })
    const start = await screen.findByRole("button", { name: /record a test/i })
    await waitFor(() => expect(start).toBeEnabled())
    await userEvent.click(start)
    expect(
      await screen.findByRole("button", { name: /^stop$/i })
    ).toBeInTheDocument()
    expect(isBusy()).toBe(true)
    // The app answered "start", then gave up while still idle.
    emit("state", recorder({ lastError: "Less than 2 GB free disk space" }))
    expect(
      await screen.findByRole("button", { name: /record a test/i })
    ).toBeInTheDocument()
    expect(screen.queryByRole("button", { name: /^stop$/i })).toBeNull()
    expect(isBusy()).toBe(false)
    vi.unstubAllGlobals()
  })
})

describe("useSettings", () => {
  it("puts back only the refused change, not one saved meanwhile", async () => {
    let server = { fps: 30, countdown: 3 }
    let release: (() => void) | undefined
    setFetch(async (url: string, init?: RequestInit) => {
      if (url === "/api/library")
        return new Response(JSON.stringify({ items: [] }))
      if (url === "/api/settings" && init?.method === "PATCH") {
        const p = JSON.parse(String(init.body)) as Record<string, number>
        if ("fps" in p) {
          // The fps change waits, then is refused.
          await new Promise<void>((r) => (release = r))
          return new Response(
            JSON.stringify({ error: { code: "bad_request", message: "no" } }),
            { status: 400 }
          )
        }
        server = { ...server, ...p }
        return new Response(JSON.stringify(server))
      }
      if (url === "/api/settings") return new Response(JSON.stringify(server))
      return new Response("{}")
    })
    const { factory, emit } = fakeSource()
    let patch: ReturnType<typeof useSettings>["patch"] | undefined
    function Probe() {
      const st = useSettings()
      patch = st.patch
      return (
        <span data-testid="s">
          {st.settings ? `${st.settings.fps}/${st.settings.countdown}` : "-"}
        </span>
      )
    }
    render(
      <LiveProvider factory={factory}>
        <Probe />
      </LiveProvider>
    )
    emit("hello", { state: recorder(), permissions: null })
    await waitFor(() =>
      expect(screen.getByTestId("s")).toHaveTextContent("30/3")
    )
    let fps: Promise<boolean> | undefined
    act(() => {
      fps = patch!({ fps: 60 })
    })
    await act(() => patch!({ countdown: 5 }))
    // The app's answer to the countdown change: fps isn't saved yet.
    expect(screen.getByTestId("s")).toHaveTextContent("30/5")
    await act(async () => {
      release!()
      await fps
    })
    await waitFor(() =>
      expect(screen.getByTestId("s")).toHaveTextContent("30/5")
    )
  })
})
