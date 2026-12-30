// What the app tells the page as it happens (GET /api/events), folded into
// one state. The reducer is pure, so tests feed it events directly.

import type {
  EventMap,
  Permissions,
  RecorderState,
  Recording,
  Settings,
} from "@/lib/api"

export type Connection = "connecting" | "open" | "lost"

export interface LiveState {
  connection: Connection
  recorder: RecorderState | null
  permissions: Permissions | null
  // newest first; null until GET /api/library answers
  items: Recording[] | null
  settings: Settings | null
  mic: number
  // How many times the event stream has said hello (each connect).
  hellos: number
}

export type LiveAction =
  | { type: "connection"; value: Connection }
  | { type: "library"; items: Recording[] }
  | { type: "settings-loaded"; settings: Settings }
  | { type: "upsert"; recording: Recording }
  | { type: "drop"; id: string }
  | {
      [K in keyof EventMap]: { type: "event"; name: K; data: EventMap[K] }
    }[keyof EventMap]

export const initialLive: LiveState = {
  connection: "connecting",
  recorder: null,
  permissions: null,
  items: null,
  settings: null,
  mic: 0,
  hellos: 0,
}

// newestFirst sorts by createdAt, newest first (the order GET /api/library uses).
export function newestFirst(a: Recording, b: Recording) {
  return a.createdAt < b.createdAt ? 1 : a.createdAt > b.createdAt ? -1 : 0
}

function upsert(items: Recording[] | null, r: Recording): Recording[] | null {
  if (!items) return items
  const i = items.findIndex((x) => x.id === r.id)
  if (i === -1) return [...items, r].sort(newestFirst)
  const next = items.slice()
  next[i] = r
  return next
}

export function liveReducer(s: LiveState, a: LiveAction): LiveState {
  switch (a.type) {
    case "connection":
      return s.connection === a.value ? s : { ...s, connection: a.value }
    case "library":
      return { ...s, items: a.items.slice().sort(newestFirst) }
    case "settings-loaded":
      return { ...s, settings: a.settings }
    case "upsert":
      return { ...s, items: upsert(s.items, a.recording) }
    case "drop":
      return s.items ? { ...s, items: s.items.filter((x) => x.id !== a.id) } : s
    case "event":
      switch (a.name) {
        case "hello":
          return {
            ...s,
            connection: "open",
            hellos: s.hellos + 1,
            recorder: a.data.state,
            permissions: a.data.permissions,
            mic: a.data.state.mic.level,
          }
        case "state":
          return {
            ...s,
            recorder: a.data,
            mic: a.data.phase === "recording" ? a.data.mic.level : s.mic,
          }
        case "mic":
          return { ...s, mic: a.data.level }
        case "recording":
          return { ...s, items: upsert(s.items, a.data) }
        case "progress": {
          if (!s.items) return s
          const { id, progress } = a.data
          let changed = false
          const items = s.items.map((r) => {
            if (r.id !== id || r.progress === progress) return r
            changed = true
            return { ...r, progress }
          })
          return changed ? { ...s, items } : s
        }
        case "removed":
          return s.items
            ? { ...s, items: s.items.filter((x) => x.id !== a.data.id) }
            : s
        case "permissions":
          return { ...s, permissions: a.data }
        case "settings":
          return { ...s, settings: a.data }
        case "driveConnect":
        case "navigate":
        case "agents":
          // The provider shows it and reads the settings again.
          return s
      }
  }
  return s
}

// isLive: a recording (or its countdown) is going on.
export function isLive(r: RecorderState | null | undefined) {
  return !!r && r.phase !== "idle"
}

// pageTitle is the browser tab's title: the recording state first, so it
// shows in a crowded tab bar.
export function pageTitle(r: RecorderState | null | undefined, page: string) {
  const base = page ? `${page} · MacRec` : "MacRec"
  if (!r) return base
  switch (r.phase) {
    case "countdown":
      return `Starting in ${r.countdown ?? 0}… · ${base}`
    case "recording":
      return `● ${r.elapsedText} · ${base}`
    case "paused":
      return `❚❚ ${r.elapsedText} · ${base}`
    case "finishing":
      return `Saving… · ${base}`
    default:
      return base
  }
}
