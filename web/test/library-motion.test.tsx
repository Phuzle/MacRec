import { render, renderHook, screen, waitFor } from "@testing-library/react"
import { afterEach, describe, expect, it, vi } from "vitest"

import { RecordingCard, type CardActions } from "@/components/recording-card"
import { TooltipProvider } from "@/components/ui/tooltip"
import { useFresh, useListMotion } from "@/lib/list-motion"
import { morph } from "@/lib/motion"
import type { Recording } from "@/lib/api"
import { rec } from "./fixtures"

const actions: CardActions = {
  copyLink: vi.fn(),
  reveal: vi.fn(),
  process: vi.fn(),
  upload: vi.fn(),
  star: vi.fn(),
  remove: vi.fn(),
}

function card(r: Recording) {
  return (
    <TooltipProvider>
      <RecordingCard recording={r} actions={actions} canUpload={false} />
    </TooltipProvider>
  )
}

afterEach(() => {
  vi.restoreAllMocks()
  Reflect.deleteProperty(document, "startViewTransition")
})

describe("a recording's job", () => {
  it("shows a check for a moment when the export ends", async () => {
    const { rerender } = render(
      card(rec({ status: "processing", progress: 0.6 }))
    )
    expect(screen.getByRole("progressbar")).toHaveAttribute(
      "aria-valuenow",
      "60"
    )
    rerender(card(rec({ status: "processed", progress: 1 })))
    expect(screen.getByRole("status")).toHaveTextContent("Done")
    // It fades out after a moment; motion removes it when the fade ends.
    await waitFor(() => expect(screen.queryByText("Done")).toBeNull(), {
      timeout: 3000,
    })
  })

  it("shows no check when the export fails", () => {
    const { rerender } = render(card(rec({ status: "processing" })))
    rerender(card(rec({ status: "failed", error: "ffmpeg failed" })))
    expect(screen.queryByText("Done")).toBeNull()
  })

  it("shows no check for a recording that was already done", () => {
    render(card(rec({ status: "processed" })))
    expect(screen.queryByText("Done")).toBeNull()
  })
})

describe("useFresh", () => {
  it("marks recordings that arrive while the library is open", () => {
    const a = rec({ id: "a" })
    const b = rec({ id: "b" })
    const { result, rerender } = renderHook(({ items }) => useFresh(items), {
      initialProps: { items: [a] as Recording[] | undefined },
    })
    expect(result.current.size).toBe(0)
    rerender({ items: [b, a] })
    expect([...result.current]).toEqual(["b"])
  })

  it("doesn't mark the first list", () => {
    const { result, rerender } = renderHook(({ items }) => useFresh(items), {
      initialProps: { items: undefined as Recording[] | undefined },
    })
    rerender({ items: [rec({ id: "a" })] })
    expect(result.current.size).toBe(0)
  })
})

describe("useListMotion", () => {
  it("staggers the first list once per page load, then never again", () => {
    const items = [rec({ id: "a" }), rec({ id: "b" })]
    const first = renderHook(() => useListMotion(items, "cards"))
    expect(first.result.current.stagger).toBe(true)
    const delay = (id: string) =>
      (
        first.result.current.motionFor(items.find((r) => r.id === id)!)
          .transition as { delay: number }
      ).delay
    expect(delay("a")).toBe(0)
    expect(delay("b")).toBeGreaterThan(0)
    first.unmount()
    // Coming back to the library: no stagger.
    const again = renderHook(() => useListMotion(items, "cards"))
    expect(again.result.current.stagger).toBe(false)
  })
})

describe("morph", () => {
  it("swaps at once with reduced motion", () => {
    const start = vi.fn()
    Object.defineProperty(document, "startViewTransition", {
      value: start,
      configurable: true,
    })
    vi.spyOn(window, "matchMedia").mockImplementation(
      (q: string) =>
        ({ matches: q.includes("reduce") }) as unknown as MediaQueryList
    )
    const update = vi.fn()
    morph(update)
    expect(update).toHaveBeenCalledOnce()
    expect(start).not.toHaveBeenCalled()
  })
})
