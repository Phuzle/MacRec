import * as React from "react"
import { toast } from "sonner"

import {
  api,
  ApiError,
  eventNames,
  eventsUrl,
  type EventMap,
  type EventName,
  type Recording,
  type Settings,
} from "@/lib/api"
import { isBusy, watchBusy } from "@/lib/busy"
import { navigate } from "@/lib/router"
import {
  initialLive,
  liveReducer,
  type LiveAction,
  type LiveState,
} from "@/lib/live"

type Live = LiveState & {
  dispatch: React.Dispatch<LiveAction>
  // put: an answer from the API that already has the new item (PATCH,
  // process, ...) goes into the list at once, before its event arrives.
  put: (r: Recording) => void
  putSettings: (s: Settings) => void
}

const LiveContext = React.createContext<Live | undefined>(undefined)

type Source = Pick<EventSource, "addEventListener" | "close"> & {
  onopen: EventSource["onopen"]
  onerror: EventSource["onerror"]
  readyState?: number
}
export type SourceFactory = (url: string) => Source

const defaultFactory: SourceFactory = (url) =>
  new EventSource(url, { withCredentials: true })

// useEventStream opens an EventSource on url and calls onEvent with each
// named event's parsed data. EventSource reconnects by itself after a dropped
// connection, but gives up for good on an error answer (for example while the
// app is restarting), so then a new one is opened, waiting longer each time.
export function useEventStream(
  url: string | null,
  onEvent: <K extends EventName>(name: K, data: EventMap[K]) => void,
  opts: {
    onOpen?: () => void
    onLost?: () => void
    // onClosed: the browser gave up on the stream; a new one opens shortly.
    onClosed?: () => void
    factory?: SourceFactory
  } = {}
) {
  const handler = React.useRef(onEvent)
  const open = React.useRef(opts.onOpen)
  const lost = React.useRef(opts.onLost)
  const closed = React.useRef(opts.onClosed)
  React.useLayoutEffect(() => {
    handler.current = onEvent
    open.current = opts.onOpen
    lost.current = opts.onLost
    closed.current = opts.onClosed
  })
  const factory = opts.factory ?? defaultFactory
  React.useEffect(() => {
    if (!url) return
    let es: Source | undefined
    let retry: ReturnType<typeof setTimeout> | undefined
    let delay = 1000
    let stopped = false
    const connect = () => {
      const s = factory(url)
      es = s
      for (const name of eventNames) {
        s.addEventListener(name, (e: Event) => {
          const text = (e as MessageEvent<string>).data
          let data: unknown
          try {
            data = JSON.parse(text)
          } catch {
            return
          }
          handler.current(name, data as EventMap[typeof name])
        })
      }
      s.onopen = () => {
        delay = 1000
        open.current?.()
      }
      s.onerror = () => {
        lost.current?.()
        if (s.readyState !== 2 || stopped) return // 2 = CLOSED: the browser stopped retrying
        s.close()
        closed.current?.()
        retry = setTimeout(connect, delay)
        delay = Math.min(delay * 2, 15000)
      }
    }
    connect()
    return () => {
      stopped = true
      if (retry) clearTimeout(retry)
      es?.close()
    }
  }, [url, factory])
}

export function LiveProvider({
  children,
  factory,
}: {
  children: React.ReactNode
  factory?: SourceFactory
}) {
  const [state, dispatch] = React.useReducer(liveReducer, initialLive)

  // Tell the app whether this tab is busy, so "Open MacRec" leaves it alone.
  const busyNow = React.useRef<boolean | undefined>(undefined)
  const reportBusy = React.useCallback(() => {
    const b = isBusy()
    if (b === busyNow.current) return
    busyNow.current = b
    void api.setPageBusy(b).catch(() => {})
  }, [])
  React.useEffect(() => watchBusy(() => reportBusy()), [reportBusy])

  // Reads the library and the settings. A failed read is tried again (2 s,
  // doubling to 30 s), else one bad answer leaves the pages loading for good.
  // Signed out (401) stops: the sign-in page takes over.
  const retry = React.useRef<ReturnType<typeof setTimeout> | undefined>(
    undefined
  )
  const reload = React.useCallback(() => {
    clearTimeout(retry.current)
    const attempt = (delay: number) => {
      Promise.all([
        api
          .library()
          .then((r) => dispatch({ type: "library", items: r.items })),
        api
          .settings()
          .then((s) => dispatch({ type: "settings-loaded", settings: s })),
      ]).catch((e: unknown) => {
        if (e instanceof ApiError && e.status === 401) return
        retry.current = setTimeout(
          () => attempt(Math.min(delay * 2, 30_000)),
          delay
        )
      })
    }
    attempt(2000)
  }, [])
  React.useEffect(() => () => clearTimeout(retry.current), [])

  useEventStream(
    eventsUrl(),
    (name, data) => {
      dispatch({ type: "event", name, data } as LiveAction)
      // Every (re)connect: what changed while away is read again.
      if (name === "hello") {
        reload()
        // The app forgets a tab's busy state when its stream drops.
        busyNow.current = undefined
        reportBusy()
      }
      // "Open MacRec" in the menu bar while this tab is open: show that page here,
      // unless the person is in the middle of something here.
      if (name === "navigate") {
        const { path, nonce } = data as EventMap["navigate"]
        if (!path.startsWith("/") || path.startsWith("//")) return
        if (isBusy()) {
          void api.openInNewTab(path).catch(() => {})
        } else {
          navigate(path)
          markTab(nonce)
          window.focus()
        }
        // Either way, answer: the app takes silence for a closed tab.
        void api.navigated(nonce).catch(() => {})
      }
      // Settings › AI agents listens for this.
      if (name === "agents")
        window.dispatchEvent(new CustomEvent("macrec:agents", { detail: data }))
      // Google sign-in finished (or failed) in another tab.
      if (name === "driveConnect") {
        const { ok, message } = data as EventMap["driveConnect"]
        if (ok)
          toast.success("Signed in to Google Drive", { description: message })
        else
          toast.error("Google Drive sign-in failed", { description: message })
        api.settings().then(
          (s) => dispatch({ type: "settings-loaded", settings: s }),
          () => {}
        )
      }
    },
    {
      onLost: () => dispatch({ type: "connection", value: "lost" }),
      // A refused stream may mean the session is gone: any API call that gets
      // 401 shows the sign-in page.
      onClosed: () => void api.state().catch(() => {}),
      factory,
    }
  )

  const value = React.useMemo<Live>(
    () => ({
      ...state,
      dispatch,
      put: (recording) => dispatch({ type: "upsert", recording }),
      putSettings: (settings) =>
        dispatch({ type: "settings-loaded", settings }),
    }),
    [state]
  )
  return <LiveContext.Provider value={value}>{children}</LiveContext.Provider>
}

// markTab puts "#macrec-<nonce>" in the address for a few seconds: the app
// finds this tab by it to bring it forward.
function markTab(nonce: string) {
  if (!/^[a-z0-9-]{1,64}$/i.test(nonce)) return
  const mark = `#macrec-${nonce}`
  const plain = () => location.pathname + location.search
  history.replaceState(history.state, "", plain() + mark)
  setTimeout(() => {
    if (location.hash === mark) history.replaceState(history.state, "", plain())
  }, 4000)
}

export function useLive() {
  const v = React.useContext(LiveContext)
  if (!v) throw new Error("useLive must be used within LiveProvider")
  return v
}

// useMicPreview listens to the mic while mounted (GET /api/events?micPreview=1)
// and gives its level, 0...1. Nothing is recorded.
export function useMicPreview(on: boolean, factory?: SourceFactory) {
  const [level, setLevel] = React.useState(0)
  useEventStream(
    on ? eventsUrl({ micPreview: true }) : null,
    (name, data) => {
      if (name === "mic") setLevel((data as EventMap["mic"]).level)
    },
    { factory }
  )
  return on ? level : 0
}
