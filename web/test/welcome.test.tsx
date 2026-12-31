import { act, render, screen, waitFor, within } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"

import { TooltipProvider } from "@/components/ui/tooltip"
import { setFetch, type Permissions } from "@/lib/api"
import { routeFor, usePath } from "@/lib/router"
import { LiveProvider, type SourceFactory } from "@/lib/use-live"
import { SettingsPage } from "@/pages/settings"
import { WelcomePage } from "@/pages/welcome"
import { recorder } from "./fixtures"

function fakeSource() {
  const listeners = new Map<string, (e: Event) => void>()
  const src = {
    url: "",
    onopen: null,
    onerror: null,
    readyState: 1,
    addEventListener: (name: string, fn: (e: Event) => void) =>
      listeners.set(name, fn),
    close: vi.fn(),
  }
  const factory: SourceFactory = () =>
    src as unknown as ReturnType<SourceFactory>
  const emit = (name: string, data: unknown) =>
    act(() =>
      listeners.get(name)?.(
        new MessageEvent(name, { data: JSON.stringify(data) })
      )
    )
  return { factory, emit }
}

const perms = (p: Partial<Permissions> = {}): Permissions => ({
  screen: "unknown",
  microphone: "unknown",
  camera: "unknown",
  ...p,
})

let patches: unknown[] = []

function serve({ ffmpeg = true } = {}) {
  patches = []
  setFetch(async (url: string, init?: RequestInit) => {
    if (url === "/api/library")
      return new Response(JSON.stringify({ items: [] }))
    if (url === "/api/settings" && init?.method === "PATCH") {
      const p = JSON.parse(String(init.body))
      patches.push(p)
      return new Response(
        JSON.stringify({ onboarded: false, shortcutRecord: "cmd+r", ...p })
      )
    }
    if (url === "/api/settings")
      return new Response(
        JSON.stringify({ onboarded: false, shortcutRecord: "cmd+r" })
      )
    if (url === "/api/about")
      return new Response(
        JSON.stringify({
          version: "0.3.0",
          folders: { recordings: "~/Movies/MacRec", support: "~/Library" },
          ffmpeg: ffmpeg
            ? { path: "/opt/homebrew/bin/ffmpeg", version: "8.0" }
            : null,
        })
      )
    return new Response("{}")
  })
}

function Pages() {
  const route = routeFor(usePath())
  if (route.page === "welcome") return <WelcomePage step={route.step} />
  if (route.page === "settings") return <SettingsPage section="about" />
  return <p>The library</p>
}

function open(path: string, permissions: Permissions) {
  window.history.replaceState(null, "", path)
  window.dispatchEvent(new PopStateEvent("popstate"))
  const { factory, emit } = fakeSource()
  render(
    <TooltipProvider>
      <LiveProvider factory={factory}>
        <Pages />
      </LiveProvider>
    </TooltipProvider>
  )
  emit("hello", { state: recorder(), permissions })
  return emit
}

const card = (name: RegExp) =>
  screen.findByRole("heading", { level: 2, name }, { timeout: 3000 })

beforeEach(() => {
  vi.spyOn(window, "scrollTo").mockImplementation(() => {})
  // The mic preview opens its own stream.
  vi.stubGlobal(
    "EventSource",
    class {
      readyState = 1
      addEventListener() {}
      close() {}
    }
  )
})
afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe("first run", () => {
  it("opens the first step left to do", async () => {
    serve()
    open("/welcome", perms({ screen: "granted" }))
    expect(await card(/microphone/i)).toBeInTheDocument()
    expect(window.location.pathname).toBe("/welcome/microphone")
    expect(screen.getByText("Step 2 of 6")).toBeInTheDocument()
  })

  it("moves on by itself when the step becomes done", async () => {
    serve()
    const emit = open("/welcome/screen", perms())
    expect(await card(/screen recording/i)).toBeInTheDocument()
    emit("permissions", perms({ screen: "granted" }))
    // The tick first, then the next card.
    await waitFor(() =>
      expect(screen.getByLabelText("Screen Recording: done")).toBeVisible()
    )
    expect(await card(/microphone/i)).toBeInTheDocument()
    expect(window.location.pathname).toBe("/welcome/microphone")
  })

  it("stays on a step that was done already", async () => {
    serve()
    open("/welcome/screen", perms({ screen: "granted" }))
    expect(await card(/screen recording/i)).toBeInTheDocument()
    await new Promise((r) => setTimeout(r, 1200))
    expect(window.location.pathname).toBe("/welcome/screen")
    expect(screen.getByRole("button", { name: /next/i })).toBeInTheDocument()
  })

  it("opens a step from a link, and goes back and skips", async () => {
    serve({ ffmpeg: false })
    open("/welcome/ffmpeg", perms({ screen: "granted" }))
    expect(await card(/ffmpeg/i)).toBeInTheDocument()
    expect(
      await screen.findByRole("button", { name: /check again/i })
    ).toBeInTheDocument()
    await userEvent.click(screen.getByRole("button", { name: "Skip" }))
    expect(await card(/your shortcut/i)).toBeInTheDocument()
    await userEvent.click(screen.getByRole("button", { name: /back/i }))
    expect(await card(/ffmpeg/i)).toBeInTheDocument()
    // The dots go to any step.
    const dots = screen.getByRole("list", { name: "Steps" })
    expect(
      within(dots).getByRole("button", { name: "1. Screen Recording: done" })
    ).toBeInTheDocument()
    await userEvent.click(
      within(dots).getByRole("button", { name: "3. Camera" })
    )
    expect(await card(/camera/i)).toBeInTheDocument()
  })

  it("finishes: saves the setup as done, then opens the library", async () => {
    serve()
    open("/welcome/test", perms({ screen: "granted", microphone: "granted" }))
    expect(await card(/a test recording/i)).toBeInTheDocument()
    await userEvent.click(
      screen.getByRole("button", { name: /skip and finish/i })
    )
    expect(await screen.findByText("You're set")).toBeInTheDocument()
    await waitFor(() => expect(patches).toContainEqual({ onboarded: true }))
    expect(
      await screen.findByText("The library", undefined, { timeout: 3000 })
    ).toBeInTheDocument()
    expect(window.location.pathname).toBe("/")
  })

  it("finishes without the drawing with reduced motion", async () => {
    vi.spyOn(window, "matchMedia").mockImplementation(
      (q: string) =>
        ({
          matches: q.includes("reduce"),
          media: q,
          addEventListener() {},
          removeEventListener() {},
        }) as unknown as MediaQueryList
    )
    serve()
    open("/welcome/test", perms({ screen: "granted", microphone: "granted" }))
    await userEvent.click(
      await screen.findByRole(
        "button",
        { name: /skip and finish/i },
        { timeout: 3000 }
      )
    )
    const done = await screen.findByRole("status")
    expect(within(done).getByText("You're set")).toBeInTheDocument()
    // The still brand mark, not the drawn one.
    expect(done.querySelector("rect[rx='14']")).toBeInTheDocument()
    expect(done.querySelector("[style*='path']")).toBeNull()
    expect(
      await screen.findByText("The library", undefined, { timeout: 2000 })
    ).toBeInTheDocument()
  })
})

describe("the setup checklist in Settings › About", () => {
  it("lists every step with its state and a link into it", async () => {
    serve({ ffmpeg: false })
    open("/settings/about", perms({ screen: "granted" }))
    const list = await screen.findByRole("list", { name: "Setup steps" })
    const row = (name: string) =>
      within(list).getByText(name).closest("li") as HTMLElement
    await waitFor(() =>
      expect(within(row("ffmpeg")).getByLabelText("To do")).toBeInTheDocument()
    )
    expect(
      within(row("Screen Recording")).getByLabelText("Done")
    ).toBeInTheDocument()
    expect(
      within(list).getByRole("link", { name: "Open ffmpeg" })
    ).toHaveAttribute("href", "/welcome/ffmpeg")
    expect(
      within(list).getByRole("link", { name: "Open Screen Recording" })
    ).toHaveAttribute("href", "/welcome/screen")
  })
})
