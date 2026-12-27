import * as React from "react"
import { toast } from "sonner"

import {
  api,
  eventNames,
  eventsUrl,
  type EventMap,
  type EventName,
  type Recording,
  type Settings,
} from "@/lib/api"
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
}
export type SourceFactory = (url: string) => Source

const defaultFactory: SourceFactory = (url) =>
  new EventSource(url, { withCredentials: true })

// useEventStream opens an EventSource on url and calls onEvent with each
// named event's parsed data. EventSource reconnects by itself.
export function useEventStream(
  url: string | null,
  onEvent: <K extends EventName>(name: K, data: EventMap[K]) => void,
  opts: {
    onOpen?: () => void
    onLost?: () => void
    factory?: SourceFactory
  } = {}
) {
  const handler = React.useRef(onEvent)
  const open = React.useRef(opts.onOpen)
  const lost = React.useRef(opts.onLost)
  React.useLayoutEffect(() => {
    handler.current = onEvent
    open.current = opts.onOpen
    lost.current = opts.onLost
  })
  const factory = opts.factory ?? defaultFactory
  React.useEffect(() => {
    if (!url) return
    const es = factory(url)
    for (const name of eventNames) {
      es.addEventListener(name, (e: Event) => {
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
    es.onopen = () => open.current?.()
    es.onerror = () => lost.current?.()
    return () => es.close()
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

  const reload = React.useCallback(() => {
    api.library().then(
      (r) => dispatch({ type: "library", items: r.items }),
      () => {}
    )
    api.settings().then(
      (s) => dispatch({ type: "settings-loaded", settings: s }),
      () => {}
    )
  }, [])

  useEventStream(
    eventsUrl(),
    (name, data) => {
      dispatch({ type: "event", name, data } as LiveAction)
      // Every (re)connect: what changed while away is read again.
      if (name === "hello") reload()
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
    { onLost: () => dispatch({ type: "connection", value: "lost" }), factory }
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
