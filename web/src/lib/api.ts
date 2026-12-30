// The typed client for the app's local API. Types mirror docs/api.md (v1):
// change them there first, then here.

export type RecStatus =
  | "recorded"
  | "processing"
  | "processed"
  | "uploading"
  | "uploaded"
  | "failed"
  | "downloading"
export type Destination = "drive" | "s3"
export type ExportProfile = "share" | "web" | "archive"
export type CaptureMode = "display" | "window" | "region"

export interface Recording {
  id: string
  createdAt: string
  title: string
  duration: number
  status: RecStatus
  progress: number
  error: string | null
  note: string | null
  starred: boolean
  hasMic: boolean
  hasSystem: boolean
  hasFinal: boolean
  hasRaw: boolean
  cloudOnly: boolean
  sizeBytes: number
  trim: Trim | null
  links: Partial<Record<Destination, string>>
  shareLink: string | null
  transcript: TranscriptInfo | null
  // An AI agent (or the macrec command) asked for this recording.
  startedBy: { app: string; client: string | null } | null
  media: {
    final: string | null
    raw: string | null
    stream: string | null
    thumb: string | null
    log: string | null
    captions: string | null
  }
}

export type TranscriptStatus =
  "queued" | "downloading" | "transcribing" | "done" | "failed"

export interface TranscriptInfo {
  status: TranscriptStatus
  progress: number
  error: string | null
  languages: string[]
  segmentCount: number
  engine: string | null
}

export type Speaker = "you" | "others"

export interface Segment {
  id: string
  start: number
  end: number
  text: string
  speaker: Speaker
  language: string | null
  confidence: number | null
  words: { start: number; end: number; text: string }[]
}

export interface Transcript {
  engine: string
  model: string | null
  languages: string[]
  createdAt: string
  edited: boolean
  segments: Segment[]
  exportKept: { start: number; end: number }[] | null
}

export interface Transcription {
  available: boolean
  reason: string | null
  automatic: string | null
  languages: { id: string; name: string; installed: boolean }[]
}

export type TranscribeTracks = "both" | "voice" | "system"

export interface SearchHit {
  id: string
  at: number
  snippet: string
}

export interface Trim {
  start: number
  end: number
}

export type RecorderPhase =
  "idle" | "countdown" | "recording" | "paused" | "finishing"
export interface RecorderState {
  phase: RecorderPhase
  countdown: number | null
  elapsed: number
  elapsedText: string
  lastError: string | null
  mic: { level: number; warning: string | null }
  storage: Disk | null
  liveExport: LiveExport | null
}

// Export while recording, during a recording (docs/api.md).
export interface LiveExport {
  status: "working" | "waiting" | "upToDate"
  text: string | null
  doneSeconds: number
}

// Room left for recording (docs/api.md, "Disk"). minutesLeft is at the
// recording's rate, or outside recording at a guess for the next one.
export type DiskLevel = "ok" | "low" | "veryLow" | "full"
export interface Disk {
  freeBytes: number
  reserveBytes: number
  level: DiskLevel
  minutesLeft: number | null
}

export interface CleanupItem {
  id: string
  title: string
  bytes: number
  createdAt: string
}
export interface CleanupOffer {
  uploaded: CleanupItem[]
  raws: CleanupItem[]
  driveCopies: CleanupItem[]
  temp: { bytes: number; count: number }
  freedBytes: number | null
  freedDriveBytes: number | null
}

export type Permission = "granted" | "denied" | "unknown"
export interface Permissions {
  screen: Permission
  microphone: Permission
  camera: Permission
}
export type PermissionKind = keyof Permissions

export interface Sources {
  displays: { id: number; name: string; width: number; height: number }[]
  windows: { id: number; app: string; title: string }[]
  mics: { id: string; name: string; isDefault: boolean }[]
  cameras: { id: string; name: string }[]
}

export interface Settings {
  // Recording
  captureMode: CaptureMode
  fps: 30 | 60
  codec: "hevc" | "h264"
  outputScale: "native" | "p2160" | "p1440" | "p1080"
  countdown: number
  showCursor: boolean
  clickHighlight: boolean
  cameraBubble: boolean
  // Audio
  recordSystemAudio: boolean
  recordMic: boolean
  micDeviceId: string | null
  liveCleanMic: boolean
  echoCancel: boolean
  cleanAudio: boolean
  rnnoiseEnabled: boolean
  rnnoiseModelPath: string
  normalizeLoudness: boolean
  trimSilence: boolean
  hardwareEncode: boolean
  liveExport: boolean
  liveExportOnlyOnPower: boolean
  mixToSingleTrack: boolean
  // Auto-zoom
  autoZoom: boolean
  zoomLevel: number
  zoomOnlyBursts: boolean
  // Export
  autoProcess: boolean
  exportProfile: ExportProfile
  // Uploads
  uploadDrive: boolean
  uploadS3: boolean
  autoUpload: boolean
  afterUpload: "keep" | "deleteRaw" | "deleteLocal"
  confirmDelete: boolean
  copyLinkOnUpload: boolean
  copyLinkFrom: Destination | null
  s3Endpoint: string
  s3Region: string
  s3Bucket: string
  s3Prefix: string
  s3AccessKey: string
  s3PathStyle: boolean
  s3PublicBase: string
  s3PresignHours: number
  driveClientId: string
  driveFolderId: string
  driveShareAnyone: boolean
  // Shortcuts
  shortcutRecord: string
  shortcutPause: string
  transcribe: boolean
  transcribeLanguage: string | null
  transcribeTracks: TranscribeTracks
  liveCaptions: boolean // captions in the HUD while recording (macOS 26+)
  agentsEnabled: boolean // AI agents and the macrec command may ask to record
  // Storage
  deleteRawAfterDays: number | null
  // App
  launchAtLogin: boolean
  notifyWhenDone: boolean
  recordingsFolder: string
  onboarded: boolean
  // Read-only
  secrets: {
    s3Secret: boolean
    driveClientSecret: boolean
    driveConnected: boolean
  }
}

export type SettingsPatch = Partial<Omit<Settings, "secrets">>

export interface Storage {
  local: {
    usedBytes: number
    freeBytes: number
    count: number
    disk: Disk | null
  }
  drive: {
    usedBytes: number
    limitBytes: number | null
    appBytes: number
    appCount: number
    // full: a typical recording (typicalBytes) no longer fits
    level: "ok" | "low" | "full"
    typicalBytes: number
  } | null
  s3: { usedBytes: number; count: number } | null
  errors: Partial<Record<Destination, string>>
}

export interface About {
  apiVersion: 1
  version: string
  ffmpeg: { path: string; version: string } | null
  folders: { recordings: string; support: string }
  port: number
  docs: "https://docs.phuzle.com/macrec"
}

export interface ErrorBody {
  error: { code: ErrorCode; message: string; fix: string | null }
}
export type ErrorCode =
  | "unauthorized"
  | "forbidden_host"
  | "forbidden_origin"
  | "not_found"
  | "bad_request"
  | "busy"
  | "permission_missing"
  | "not_configured"
  | "internal"

// Events on GET /api/events, by name.
export interface EventMap {
  hello: { state: RecorderState; permissions: Permissions }
  state: RecorderState
  mic: { level: number }
  recording: Recording
  progress: { id: string; progress: number }
  removed: { id: string }
  permissions: Permissions
  settings: Settings
  driveConnect: { ok: boolean; message: string }
  navigate: { path: string; nonce: string }
  agents: Agents
}

// GET /api/agents: Settings › AI agents.
export interface AgentSession {
  id: string
  app: string
  detail: string // the code signature and the app it runs in
  signed: boolean
  client: string | null // what it calls itself
  since: string
  allowedUntilDisconnect: boolean
  recording: boolean
}
export interface AgentActivity {
  at: string
  app: string
  client: string | null
  action: string
  outcome: string
  detail: string | null
}
export interface Agents {
  enabled: boolean
  command: string
  executable: string
  connected: AgentSession[]
  activity: AgentActivity[]
}
export type EventName = keyof EventMap
export const eventNames: EventName[] = [
  "hello",
  "state",
  "mic",
  "recording",
  "progress",
  "removed",
  "permissions",
  "settings",
  "driveConnect",
  "navigate",
  "agents",
]

// ApiError is an answer that was not 2xx: the server's message in plain
// words, and what to do about it, if anything.
export class ApiError extends Error {
  readonly status: number
  readonly code: ErrorCode | "network"
  readonly fix: string | null
  constructor(
    status: number,
    code: ApiError["code"],
    message: string,
    fix: string | null = null
  ) {
    super(message)
    this.name = "ApiError"
    this.status = status
    this.code = code
    this.fix = fix
  }
}

let onSignedOut: (() => void) | undefined
// setSignedOutHandler is called on any 401: the page shows how to sign in.
export function setSignedOutHandler(fn: (() => void) | undefined) {
  onSignedOut = fn
}

type Fetch = (input: string, init?: RequestInit) => Promise<Response>
let fetcher: Fetch = (input, init) => fetch(input, init)
// setFetch swaps fetch (tests).
export function setFetch(f: Fetch) {
  fetcher = f
}

export async function request<T>(
  method: string,
  path: string,
  body?: unknown
): Promise<T> {
  let res: Response
  try {
    res = await fetcher(path, {
      method,
      credentials: "same-origin",
      headers:
        body === undefined
          ? { Accept: "application/json" }
          : { Accept: "application/json", "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    })
  } catch {
    throw new ApiError(
      0,
      "network",
      "MacRec is not answering.",
      "Check that MacRec is running in the menu bar."
    )
  }
  if (res.status === 204) return undefined as T
  const text = await res.text()
  let data: unknown = undefined
  if (text) {
    try {
      data = JSON.parse(text)
    } catch {
      data = undefined
    }
  }
  if (!res.ok) {
    const err = (data as ErrorBody | undefined)?.error
    if (res.status === 401) onSignedOut?.()
    throw new ApiError(
      res.status,
      err?.code ?? codeFor(res.status),
      err?.message ?? `MacRec answered ${res.status}.`,
      err?.fix ?? null
    )
  }
  return data as T
}

// codeFor guesses the code of an error answer that has no JSON body, from
// the HTTP status the contract gives each code.
function codeFor(status: number): ErrorCode {
  switch (status) {
    case 400:
      return "bad_request"
    case 401:
      return "unauthorized"
    case 404:
      return "not_found"
    default:
      return "internal"
  }
}

const enc = encodeURIComponent

export const api = {
  about: () => request<About>("GET", "/api/about"),
  state: () => request<RecorderState>("GET", "/api/state"),
  start: (
    body: { mode?: CaptureMode; displayId?: number; windowId?: number } = {}
  ) => request<RecorderState>("POST", "/api/record/start", body),
  stop: () => request<RecorderState>("POST", "/api/record/stop"),
  pause: () => request<RecorderState>("POST", "/api/record/pause"),
  resume: () => request<RecorderState>("POST", "/api/record/resume"),
  cancel: () => request<RecorderState>("POST", "/api/record/cancel"),
  sources: () => request<Sources>("GET", "/api/sources"),
  permissions: () => request<Permissions>("GET", "/api/permissions"),
  requestPermission: (kind: PermissionKind) =>
    request<{ permissions: Permissions; openedSystemSettings: boolean }>(
      "POST",
      `/api/permissions/${kind}/request`
    ),
  settings: () => request<Settings>("GET", "/api/settings"),
  patchSettings: (patch: SettingsPatch) =>
    request<Settings>("PATCH", "/api/settings", patch),
  setS3Secret: (secret: string) =>
    request<{ s3Secret: boolean }>("PUT", "/api/secrets/s3", { secret }),
  setDriveSecret: (clientSecret: string) =>
    request<{ driveClientSecret: boolean }>("PUT", "/api/secrets/drive", {
      clientSecret,
    }),
  driveConnect: () => request<{ started: true }>("POST", "/api/drive/connect"),
  setPageBusy: (busy: boolean) =>
    request<void>("PUT", `/api/pages/${pageId}`, { busy }),
  openInNewTab: (path: string) => request<void>("POST", "/api/open", { path }),
  // Confirms a "navigate", so the app knows this tab is alive.
  navigated: (nonce: string) =>
    request<void>("POST", "/api/navigated", { nonce }),
  driveDisconnect: () => request<Settings>("POST", "/api/drive/disconnect"),
  test: (dest: Destination) =>
    request<{ ok: boolean; message: string }>("POST", `/api/test/${dest}`),
  agents: () => request<Agents>("GET", "/api/agents"),
  disconnectAgent: (id: string) =>
    request<Agents>("POST", `/api/agents/${enc(id)}/disconnect`),
  storage: () => request<Storage>("GET", "/api/storage"),
  cleanup: () => request<CleanupOffer>("GET", "/api/storage/cleanup"),
  runCleanup: (body: {
    deleteLocal?: string[]
    deleteRaw?: string[]
    deleteDrive?: string[]
    temp?: boolean
  }) => request<CleanupOffer>("POST", "/api/storage/cleanup", body),
  chooseFolder: () =>
    request<{ path: string | null }>("POST", "/api/folders/recordings/choose"),
  revealFolder: (which: "recordings" | "support") =>
    request<{ ok: true }>("POST", `/api/folders/${which}/reveal`),
  library: () => request<{ items: Recording[] }>("GET", "/api/library"),
  recording: (id: string) =>
    request<Recording>("GET", `/api/library/${enc(id)}`),
  patchRecording: (
    id: string,
    patch: { title?: string; starred?: boolean; trim?: Trim | null }
  ) => request<Recording>("PATCH", `/api/library/${enc(id)}`, patch),
  process: (
    id: string,
    body: { skipRnnoise?: boolean; profile?: ExportProfile } = {}
  ) => request<Recording>("POST", `/api/library/${enc(id)}/process`, body),
  upload: (id: string, destinations?: Destination[]) =>
    request<Recording>(
      "POST",
      `/api/library/${enc(id)}/upload`,
      destinations ? { destinations } : {}
    ),
  download: (id: string) =>
    request<Recording>("POST", `/api/library/${enc(id)}/download`),
  cancelJob: (id: string) =>
    request<Recording>("POST", `/api/library/${enc(id)}/cancel`),
  reveal: (id: string) =>
    request<Recording>("POST", `/api/library/${enc(id)}/reveal`),
  copyLink: (id: string) =>
    request<Recording>("POST", `/api/library/${enc(id)}/copy-link`),
  deleteCloud: (id: string) =>
    request<Recording>("POST", `/api/library/${enc(id)}/delete-cloud`),
  transcription: () => request<Transcription>("GET", "/api/transcription"),
  transcript: (id: string) =>
    request<Transcript>("GET", `/api/library/${enc(id)}/transcript`),
  transcribe: (
    id: string,
    body: { language?: string; tracks?: TranscribeTracks } = {}
  ) => request<Recording>("POST", `/api/library/${enc(id)}/transcript`, body),
  saveTranscript: (
    id: string,
    segments: Pick<Segment, "id" | "start" | "end" | "text" | "speaker">[]
  ) =>
    request<Transcript>("PUT", `/api/library/${enc(id)}/transcript`, {
      segments,
    }),
  search: (q: string) =>
    request<{ hits: SearchHit[] }>(
      "GET",
      `/api/search?q=${encodeURIComponent(q)}`
    ),
  remove: (id: string, opts: { cloud?: boolean } = {}) =>
    request<void>(
      "DELETE",
      `/api/library/${enc(id)}${opts.cloud ? "?cloud=1" : ""}`
    ),
}

// playable is the address <video> plays: the export, else the raw capture,
// else the cloud stream.
export function playable(r: Recording): string | null {
  return r.media.final ?? r.media.raw ?? r.media.stream
}

export function isBusy(
  r: Pick<Recording, "status"> & Partial<Pick<Recording, "transcript">>
) {
  return (
    r.status === "processing" ||
    r.status === "uploading" ||
    r.status === "downloading" ||
    isTranscribing(r)
  )
}

// isTranscribing: a transcript is on its way (the app runs one job at a time
// per recording, so exports and uploads wait for it).
export function isTranscribing(r: Partial<Pick<Recording, "transcript">>) {
  const s = r.transcript?.status
  return s === "queued" || s === "downloading" || s === "transcribing"
}

// This tab's id: the app sends "navigate" only to an idle tab, by this id.
export const pageId: string =
  typeof crypto !== "undefined" && "randomUUID" in crypto
    ? crypto.randomUUID()
    : Math.random().toString(36).slice(2)

export function eventsUrl(opts: { micPreview?: boolean } = {}) {
  return opts.micPreview
    ? "/api/events?micPreview=1"
    : `/api/events?page=${pageId}`
}
