import { act, fireEvent, render, screen, waitFor } from "@testing-library/react"
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"

import { changePage, sharedMediaName, useReveal } from "@/lib/motion"
import { goBack, Link, navigate, routeFor, usePath } from "@/lib/router"

// A stand-in for document.startViewTransition: the update runs when the
// test says, as the browser runs it after taking the old page's picture.
function fakeViewTransitions() {
  const pending: (() => void)[] = []
  let finish!: () => void
  const start = vi.fn((update: () => void) => {
    pending.push(update)
    return { finished: new Promise<void>((r) => (finish = r)) }
  })
  Object.defineProperty(document, "startViewTransition", {
    value: start,
    configurable: true,
  })
  return {
    start,
    runUpdate: () => act(() => pending.shift()?.()),
    finish: () => act(async () => finish()),
  }
}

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

function onScreen(el: HTMLElement) {
  el.getBoundingClientRect = () =>
    ({ top: 10, bottom: 100, left: 0, right: 160, width: 160 }) as DOMRect
}

function Pages() {
  const route = routeFor(usePath())
  return (
    <main data-page={route.page}>
      {route.page === "library" && (
        <>
          <h1>Library</h1>
          <div data-testid="card" data-shared-media="a" ref={keepOnScreen} />
          <Link href="/recordings/a">Open</Link>
        </>
      )}
      {route.page === "recording" && (
        <>
          <h1>Recording {route.id}</h1>
          <div data-testid="player" data-shared-media="a" ref={keepOnScreen} />
          <button onClick={() => goBack("/")}>Back</button>
        </>
      )}
      {route.page === "settings" && <h1>Settings</h1>}
    </main>
  )
}
const keepOnScreen = (el: HTMLDivElement | null) => {
  if (el) onScreen(el)
}

beforeEach(() => {
  vi.spyOn(window, "scrollTo").mockImplementation(() => {})
  window.history.replaceState(null, "", "/")
  window.dispatchEvent(new PopStateEvent("popstate"))
  reducedMotion(false)
})
afterEach(() => {
  Reflect.deleteProperty(document, "startViewTransition")
  vi.restoreAllMocks()
})

describe("changePage", () => {
  it("changes at once without the View Transitions API", () => {
    const update = vi.fn()
    changePage(update)
    expect(update).toHaveBeenCalledOnce()
  })

  it("changes at once with reduced motion", () => {
    const vt = fakeViewTransitions()
    reducedMotion(true)
    const update = vi.fn()
    changePage(update)
    expect(update).toHaveBeenCalledOnce()
    expect(vt.start).not.toHaveBeenCalled()
  })

  it("names the page only while it changes", async () => {
    const vt = fakeViewTransitions()
    const main = document.createElement("main")
    main.dataset.page = "library"
    document.body.append(main)
    changePage(() => {})
    expect(main.style.viewTransitionName).toBe("page")
    vt.runUpdate()
    expect(main.style.viewTransitionName).toBe("page")
    await vt.finish()
    expect(main.style.viewTransitionName).toBe("")
    main.remove()
  })
})

describe("page changes", () => {
  it("moves the recording's picture from the card to the player", async () => {
    const vt = fakeViewTransitions()
    render(<Pages />)
    const card = screen.getByTestId("card")
    fireEvent.click(screen.getByText("Open"))

    // The address changed, but the old page stays until its picture is taken.
    expect(window.location.pathname).toBe("/recordings/a")
    expect(screen.getByText("Library")).toBeInTheDocument()
    expect(card.style.viewTransitionName).toBe(sharedMediaName)

    vt.runUpdate()
    expect(screen.getByText("Recording a")).toBeInTheDocument()
    const player = screen.getByTestId("player")
    expect(player.style.viewTransitionName).toBe(sharedMediaName)

    await vt.finish()
    expect(player.style.viewTransitionName).toBe("")
  })

  it("goes back with the browser's Back and restores the scroll", async () => {
    const scrollTo = vi.mocked(window.scrollTo)
    render(<Pages />)
    Object.defineProperty(window, "scrollY", { value: 420, configurable: true })
    fireEvent.click(screen.getByText("Open"))
    expect(scrollTo).toHaveBeenLastCalledWith(0, 0)
    Object.defineProperty(window, "scrollY", { value: 0, configurable: true })

    fireEvent.click(screen.getByText("Back"))
    await waitFor(() => expect(screen.getByText("Library")).toBeInTheDocument())
    expect(window.location.pathname).toBe("/")
    expect(scrollTo).toHaveBeenLastCalledWith(0, 420)
  })

  it("draws the new page at once with reduced motion", () => {
    const vt = fakeViewTransitions()
    reducedMotion(true)
    render(<Pages />)
    act(() => navigate("/settings/audio"))
    expect(vt.start).not.toHaveBeenCalled()
    expect(screen.getByText("Settings")).toBeInTheDocument()
    expect(screen.queryByText("Library")).not.toBeInTheDocument()
  })

  it("doesn't animate a change of the query string", () => {
    const vt = fakeViewTransitions()
    render(<Pages />)
    act(() => navigate("/?filter=starred"))
    expect(vt.start).not.toHaveBeenCalled()
    expect(screen.getByText("Library")).toBeInTheDocument()
  })
})

describe("useReveal", () => {
  function Box({ ready }: { ready: boolean }) {
    const reveal = useReveal(ready)
    return ready ? <p className={reveal}>Loaded</p> : <p>Loading</p>
  }

  it("fades in content that replaces a skeleton", () => {
    const { rerender } = render(<Box ready={false} />)
    rerender(<Box ready />)
    expect(screen.getByText("Loaded")).toHaveClass("motion-reveal")
  })

  it("shows content that was there from the start as it is", () => {
    render(<Box ready />)
    expect(screen.getByText("Loaded")).not.toHaveClass("motion-reveal")
  })
})
