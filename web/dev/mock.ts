// A mock of MacRec's local API (docs/api.md), for working on the web UI
// without the app, like ferrybox's web/dev:
//
//	bun run mock        # this server, on 127.0.0.1:7399 (MOCK_PORT)
//	bun run dev         # vite; starts this mock too unless MACREC_API is set
//
// Everything in the contract is here: SSE with a simulated recording
// (countdown, elapsed time, mic level), processing and upload progress,
// fixture recordings in every status (one failed, with a log), seekable
// media (Range requests) from a small generated test video, and access.
//
// Access: open by default. MOCK_AUTH=1 asks for the session cookie like the
// app; sign in with /auth?t=dev (or a token from GET /__mock/token).
//
// Dev hooks (not in the app):
//	POST /__mock/reset                 back to the fixtures
//	POST /__mock/scenario?name=<name>  default | first-run | empty
//	GET  /__mock/token                 a one-time sign-in token
//
// State lives in memory until a reset or a restart. This folder is never
// imported by src/, so it is not in the build.

import { join } from "node:path"

import type {
  CaptureMode,
  CleanupOffer,
  Destination,
  Disk,
  EventMap,
  EventName,
  ExportProfile,
  Permissions,
  RecorderState,
  Recording,
  Segment,
  Storage,
  Transcript,
} from "../src/lib/api"
import {
  about,
  agents,
  defaultSettings,
  failedLog,
  ids,
  media,
  permissions as startPermissions,
  recordings,
  sources,
  thumbOf,
  transcriptDone,
  transcriptFor,
} from "./fixtures"

// The mock's Google Drive: MOCK_DRIVE=full or low shows those levels.
const driveLevel = (Bun.env.MOCK_DRIVE ?? "ok") as "ok" | "low" | "full"

// The mock's free disk space (see disk() below).
const freeBytes = Number(Bun.env.MOCK_FREE_GB ?? 182.4) * 1e9

const port = Number(Bun.env.MOCK_PORT ?? 7399)
const auth = Bun.env.MOCK_AUTH === "1"
const mediaDir = join(import.meta.dir, "media")
const sample = join(mediaDir, "sample.mp4")
const cookieName = "macrec_session"

type Scenario = "default" | "first-run" | "empty"

// ---- state

type Client = {
  id: number
  send: (event: string, data: unknown) => void
  micPreview: boolean
  close: () => void
}

let state = fresh("default")
const clients = new Map<number, Client>()
let nextClient = 1
const sessions = new Set<string>()
const tokens = new Set<string>(["dev"])

function fresh(scenario: Scenario) {
  const settings = defaultSettings()
  let items = recordings()
  let perms: Permissions = startPermissions()
  let ffmpeg = true
  if (scenario === "first-run") {
    settings.onboarded = false
    settings.uploadDrive = false
    settings.uploadS3 = false
    settings.secrets = {
      s3Secret: false,
      driveClientSecret: false,
      driveConnected: false,
    }
    perms = { screen: "unknown", microphone: "unknown", camera: "unknown" }
    items = []
    ffmpeg = true
  }
  if (scenario === "empty") items = []
  const transcripts = new Map<string, Transcript>()
  for (const r of items)
    if (r.transcript?.status === "done")
      transcripts.set(r.id, transcriptFor(r.duration, r.createdAt))
  return {
    transcripts,
    scenario,
    settings,
    items,
    permissions: perms,
    ffmpeg,
    recorder: idle(),
    tempCleared: false,
    // what a process call on the failed fixture does: fail once more with
    // RNNoise, then pass without it
    jobs: new Map<string, ReturnType<typeof setInterval>>(),
  }
}

function idle(): RecorderState {
  return {
    phase: "idle",
    countdown: null,
    elapsed: 0,
    elapsedText: "00:00",
    lastError: null,
    mic: { level: 0, warning: null },
    storage: disk(),
    liveExport: null,
  }
}

// The disk as the app reports it: free space, the 1 GB reserve, and minutes
// at about 3.4 MB/s (a Retina display at 60 fps). MOCK_FREE_GB sets the
// free space, to see the low-space warnings (set at the top).
function disk(free = freeBytes): Disk {
  const reserve = 1e9
  const minutes = Math.max(0, Math.floor((free - reserve) / 3.4e6 / 60))
  const level =
    free <= reserve || minutes < 1
      ? "full"
      : minutes < 5
        ? "veryLow"
        : minutes < 15 || free < 5e9
          ? "low"
          : "ok"
  return {
    freeBytes: free,
    reserveBytes: reserve,
    level,
    minutesLeft: minutes,
  }
}

function cleanupOffer(
  freed: number | null = null,
  freedDrive: number | null = null
): CleanupOffer {
  const item = (r: Recording, bytes: number) => ({
    id: r.id,
    title: r.title,
    bytes,
    createdAt: r.createdAt,
  })
  const idle = state.items.filter((r) => !isBusyStatus(r))
  return {
    uploaded: idle
      .filter((r) => r.status === "uploaded" && !r.cloudOnly)
      .map((r) => item(r, r.sizeBytes))
      .sort((a, b) => b.bytes - a.bytes),
    raws: idle
      .filter((r) => r.hasFinal && r.hasRaw)
      .map((r) => item(r, Math.round(r.sizeBytes * 0.8)))
      .sort((a, b) => b.bytes - a.bytes),
    driveCopies: idle
      .filter((r) => r.links.drive && !r.cloudOnly)
      .map((r) => item(r, r.sizeBytes))
      .sort((a, b) => b.bytes - a.bytes),
    temp: { bytes: 412_000_000, count: state.tempCleared ? 0 : 3 },
    freedBytes: freed,
    freedDriveBytes: freedDrive,
  }
}

// elapsedText is the menu bar's text: "04:07" or "1:04:07".
export function elapsedText(seconds: number) {
  const t = Math.floor(seconds)
  const h = Math.floor(t / 3600)
  const mm = String(Math.floor((t % 3600) / 60)).padStart(2, "0")
  const ss = String(t % 60).padStart(2, "0")
  return h > 0 ? `${h}:${mm}:${ss}` : `${mm}:${ss}`
}

function broadcast<K extends EventName>(name: K, data: EventMap[K]) {
  for (const c of clients.values()) c.send(name, data)
}

// Ids are lowercase UUIDs; routes accept either case.
function find(id: string) {
  const want = id.toLowerCase()
  return state.items.find((r) => r.id === want)
}

function isBusyStatus(r: Recording) {
  return ["processing", "uploading", "downloading"].includes(r.status)
}

let driveSignIn: ReturnType<typeof setTimeout> | undefined

// ---- transcripts

async function transcriptRoutes(
  req: Request,
  path: string,
  method: string
): Promise<Response | null> {
  if (path === "/api/transcription" && method === "GET")
    return json({
      available: true,
      reason: null,
      automatic: "en-US",
      languages: [
        { id: "de-DE", name: "German (Germany)", installed: false },
        { id: "en-GB", name: "English (United Kingdom)", installed: true },
        { id: "en-US", name: "English (United States)", installed: true },
        { id: "fr-FR", name: "French (France)", installed: false },
        { id: "hi-IN", name: "Hindi (India)", installed: false },
      ],
    })
  if (path === "/api/search" && method === "GET") {
    const q = fold(new URL(req.url).searchParams.get("q") ?? "")
    const words = q.split(/\s+/).filter(Boolean)
    const hits = words.length
      ? state.items.flatMap((r) => {
          const t = state.transcripts.get(r.id)
          if (!t) return []
          const all = fold(t.segments.map((s) => s.text).join(" "))
          if (!words.every((w) => all.includes(w))) return []
          const s =
            t.segments.find((s) => fold(s.text).includes(words[0])) ??
            t.segments[0]
          return [{ id: r.id, at: s.start, snippet: s.text }]
        })
      : []
    return json({ hits })
  }
  const m = /^\/api\/library\/([^/]+)\/(transcript|transcript\.vtt)$/.exec(path)
  if (!m) return null
  const r = find(m[1])
  if (!r) throw new HttpError(404, "not_found", "There is no such recording.")
  const t = state.transcripts.get(r.id)
  if (m[2] === "transcript.vtt" && method === "GET") {
    if (!t) throw new HttpError(404, "not_found", "No transcript.")
    const stamp = (x: number) =>
      new Date(Math.max(0, x) * 1000).toISOString().slice(11, 23)
    const both = new Set(t.segments.map((s) => s.speaker)).size > 1
    const body =
      "WEBVTT\n\n" +
      t.segments
        .map(
          (s, i) =>
            `${i + 1}\n${stamp(s.start)} --> ${stamp(s.end)}\n${both ? (s.speaker === "you" ? "You: " : "Others: ") : ""}${s.text}\n`
        )
        .join("\n")
    return new Response(body, {
      headers: { "Content-Type": "text/vtt; charset=utf-8" },
    })
  }
  if (m[2] !== "transcript") return null
  if (method === "GET") {
    if (!t)
      throw new HttpError(
        404,
        "not_found",
        "This recording has no transcript.",
        "Transcribe it first."
      )
    return json(t)
  }
  const busy = state.jobs.has(r.id) || isBusyStatus(r)
  if (busy)
    throw new HttpError(
      409,
      "busy",
      "This recording is already being worked on.",
      "Wait for it, or cancel it first."
    )
  if (method === "PUT") {
    if (!t)
      throw new HttpError(404, "not_found", "This recording has no transcript.")
    const b = await body<{ segments: Segment[] }>(req)
    if (!Array.isArray(b.segments))
      throw new HttpError(400, "bad_request", "Send { segments: [...] }.")
    const old = new Map(t.segments.map((s) => [s.id, s]))
    const segments = b.segments
      .map((s, i) => {
        if (!(s.start >= 0 && s.end > s.start))
          throw new HttpError(
            400,
            "bad_request",
            `"segments[${i}]" needs 0 ≤ start < end.`
          )
        const prev = old.get(s.id)
        return {
          id: s.id ?? `e${i + 1}`,
          start: s.start,
          end: s.end,
          text: s.text.trim(),
          speaker: s.speaker,
          language: prev?.language ?? "en-US",
          confidence: prev?.text === s.text.trim() ? prev.confidence : null,
          words: [],
        }
      })
      .filter((s) => s.text)
      .sort((a, b) => a.start - b.start)
    const next = { ...t, edited: true, segments }
    state.transcripts.set(r.id, next)
    change(r, {
      transcript: {
        ...(r.transcript ?? transcriptDone()),
        segmentCount: segments.length,
      },
    })
    return json(next)
  }
  if (method === "POST") {
    if (!r.hasRaw)
      throw new HttpError(
        400,
        "bad_request",
        "The raw capture isn't on this Mac, so it can't be transcribed."
      )
    transcribe(r)
    return json(r)
  }
  return null
}

// transcribe pretends: a moment of model download, then a few seconds of
// transcribing, then the made-up walkthrough.
function transcribe(r: Recording) {
  const info = (patch: Partial<NonNullable<Recording["transcript"]>>) =>
    change(r, {
      transcript: {
        status: "queued",
        progress: 0,
        error: null,
        languages: [],
        segmentCount: 0,
        engine: "apple",
        ...patch,
      },
    })
  info({ status: "queued" })
  let tick = 0
  const t = setInterval(() => {
    tick++
    if (tick <= 4) info({ status: "downloading", progress: tick / 4 })
    else if (tick <= 16)
      info({ status: "transcribing", progress: (tick - 4) / 12 })
    else {
      clearInterval(t)
      state.jobs.delete(r.id)
      state.transcripts.set(
        r.id,
        transcriptFor(r.duration, new Date().toISOString())
      )
      change(r, {
        transcript: transcriptDone(),
        media: { ...r.media, captions: `/api/library/${r.id}/transcript.vtt` },
      })
    }
  }, 250)
  state.jobs.set(r.id, t)
}

function fold(s: string) {
  return s
    .normalize("NFD")
    .replace(/\p{Diacritic}/gu, "")
    .toLowerCase()
}

function change(r: Recording, patch: Partial<Recording>) {
  Object.assign(r, patch)
  broadcast("recording", r)
  return r
}

// ---- the recorder

let recTimer: ReturnType<typeof setInterval> | undefined
let micTimer: ReturnType<typeof setInterval> | undefined
let startedMode: CaptureMode = "display"

function setRecorder(patch: Partial<RecorderState>) {
  state.recorder = { ...state.recorder, ...patch }
  broadcast("state", state.recorder)
}

// A voice: bursts of level with pauses.
let micPhase = 0
function micLevel() {
  micPhase += 0.1
  const speaking = Math.sin(micPhase * 0.7) > -0.2
  const v = speaking
    ? 0.35 +
      0.35 * Math.abs(Math.sin(micPhase * 5.3)) * Math.random() +
      0.1 * Math.random()
    : 0.03 * Math.random()
  return Math.min(1, Math.round(v * 100) / 100)
}

function ensureMicTimer() {
  const want =
    state.recorder.phase === "recording" ||
    [...clients.values()].some((c) => c.micPreview)
  if (want && !micTimer) {
    micTimer = setInterval(() => {
      const level = micLevel()
      for (const c of clients.values())
        if (c.micPreview || state.recorder.phase === "recording")
          c.send("mic", { level })
      if (state.recorder.phase === "recording") state.recorder.mic.level = level
    }, 100)
  } else if (!want && micTimer) {
    clearInterval(micTimer)
    micTimer = undefined
  }
}

function startRecording(mode: CaptureMode) {
  if (state.recorder.phase !== "idle")
    throw new HttpError(
      409,
      "busy",
      "A recording is already going on.",
      "Stop it from the menu bar or the bar at the top first."
    )
  if (state.permissions.screen !== "granted")
    throw new HttpError(
      403,
      "permission_missing",
      "MacRec can't record the screen yet.",
      "Allow Screen Recording in Settings › About, then try again."
    )
  startedMode = mode
  let left = state.settings.countdown
  const begin = () => {
    setRecorder({
      phase: "recording",
      countdown: null,
      elapsed: 0,
      elapsedText: "00:00",
      lastError: null,
    })
    ensureMicTimer()
    recTimer = setInterval(() => {
      if (state.recorder.phase !== "recording") return
      const elapsed = state.recorder.elapsed + 1
      // Export while recording: pieces up to 12 s behind, on 2 s steps.
      const s = state.settings
      const live = s.liveExport && s.autoProcess && !s.autoZoom
      setRecorder({
        elapsed,
        elapsedText: elapsedText(elapsed),
        liveExport: live
          ? {
              status: "upToDate",
              text: "Exporting as you go",
              doneSeconds: Math.max(0, Math.floor((elapsed - 12) / 2) * 2),
            }
          : null,
      })
    }, 1000)
  }
  if (left <= 0) {
    begin()
    return
  }
  setRecorder({ phase: "countdown", countdown: left })
  recTimer = setInterval(() => {
    left--
    if (left > 0) setRecorder({ countdown: left })
    else {
      clearInterval(recTimer)
      begin()
    }
  }, 1000)
}

function stopRecording() {
  const { phase, elapsed } = state.recorder
  if (phase === "countdown") return cancelCountdown()
  if (phase !== "recording" && phase !== "paused") return
  clearInterval(recTimer)
  setRecorder({ phase: "finishing" })
  ensureMicTimer()
  setTimeout(() => {
    const id = crypto.randomUUID()
    const now = new Date()
    const r: Recording = {
      id,
      createdAt: now.toISOString(),
      title: `Recording ${now.toLocaleDateString("en-GB")} ${now.toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" })}`,
      duration: Math.max(1, elapsed),
      status: "recorded",
      progress: 0,
      error: null,
      note: null,
      starred: false,
      hasMic: state.settings.recordMic,
      hasSystem: state.settings.recordSystemAudio,
      hasFinal: false,
      hasRaw: true,
      cloudOnly: false,
      sizeBytes: Math.max(1, elapsed) * 9_000_000,
      trim: null,
      links: {},
      shareLink: null,
      transcript: null,
      startedBy: null,
      media: media(id, { raw: true }),
    }
    void startedMode
    state.items.unshift(r)
    broadcast("recording", r)
    setRecorder(idle())
    ensureMicTimer()
    if (state.settings.autoProcess) process(r, {})
  }, 1200)
}

function cancelCountdown() {
  if (state.recorder.phase !== "countdown") return
  clearInterval(recTimer)
  setRecorder(idle())
}

// ---- jobs

function runJob(
  r: Recording,
  status: Recording["status"],
  seconds: number,
  done: () => void
) {
  stopJob(r.id)
  change(r, { status, progress: 0, error: null })
  const steps = seconds * 4
  let i = 0
  const t = setInterval(() => {
    i++
    const progress = Math.min(1, i / steps)
    r.progress = progress
    broadcast("progress", { id: r.id, progress })
    if (i >= steps) {
      stopJob(r.id)
      done()
    }
  }, 250)
  state.jobs.set(r.id, t)
}

function stopJob(id: string) {
  const t = state.jobs.get(id)
  if (t) clearInterval(t)
  state.jobs.delete(id)
}

function process(
  r: Recording,
  opts: { skipRnnoise?: boolean; profile?: ExportProfile }
) {
  if (!r.hasRaw)
    throw new HttpError(
      400,
      "bad_request",
      "There is no raw capture to process on this Mac.",
      "Download it first."
    )
  const failsWithRnnoise = r.id === ids.failed && !opts.skipRnnoise
  runJob(r, "processing", failsWithRnnoise ? 3 : 5, () => {
    if (failsWithRnnoise) {
      change(r, {
        status: "failed",
        progress: 0,
        error:
          "Processing failed: the audio cleanup produced invalid audio (ffmpeg: [aac] Input contains (near) NaN/+-Inf).",
        media: { ...r.media, log: `/media/${r.id}/log` },
      })
      return
    }
    change(r, {
      status: "processed",
      progress: 1,
      error: null,
      hasFinal: true,
      note: opts.skipRnnoise
        ? "RNNoise skipped: it produced invalid audio."
        : r.note,
      sizeBytes: Math.round(r.duration * 120_000),
      media: { ...r.media, final: `/media/${r.id}/final` },
    })
    if (
      state.settings.autoUpload &&
      (state.settings.uploadDrive || state.settings.uploadS3)
    )
      upload(r, undefined)
  })
}

function upload(r: Recording, destinations: Destination[] | undefined) {
  const on: Destination[] =
    destinations ??
    ([
      state.settings.uploadS3 && "s3",
      state.settings.uploadDrive && "drive",
    ].filter(Boolean) as Destination[])
  if (on.length === 0)
    throw new HttpError(
      409,
      "not_configured",
      "No upload destination is set up.",
      "Turn on S3 or Google Drive in Settings › Uploads."
    )
  if (!r.hasFinal && !r.cloudOnly)
    throw new HttpError(
      400,
      "bad_request",
      "Export this recording before uploading it.",
      null
    )
  runJob(r, "uploading", 4, () => {
    const links = { ...r.links }
    for (const d of on)
      links[d] =
        d === "s3"
          ? `https://cdn.example.com/macrec/${r.id.slice(-6)}.mp4`
          : `https://drive.google.com/file/d/1${r.id.replace(/-/g, "").slice(0, 24)}/view`
    const from = state.settings.copyLinkFrom
    change(r, {
      status: "uploaded",
      progress: 1,
      links,
      // Like the app: no choice saved copies the first destination, Drive before S3.
      shareLink: (from && links[from]) ?? links.drive ?? links.s3 ?? null,
    })
  })
}

// Busy fixtures move on their own, so the library shows live progress.
function tickFixtures() {
  for (const r of state.items) {
    if (state.jobs.has(r.id)) continue
    if (
      r.status !== "processing" &&
      r.status !== "uploading" &&
      r.status !== "downloading"
    )
      continue
    const step = r.status === "downloading" ? 0.004 : 0.01
    r.progress = Math.min(0.97, r.progress + step)
    broadcast("progress", {
      id: r.id,
      progress: Math.round(r.progress * 1000) / 1000,
    })
  }
}
setInterval(tickFixtures, 500)

// ---- HTTP

class HttpError extends Error {
  status: number
  code: string
  fix: string | null
  constructor(
    status: number,
    code: string,
    message: string,
    fix: string | null = null
  ) {
    super(message)
    this.status = status
    this.code = code
    this.fix = fix
  }
}

function json(
  data: unknown,
  status = 200,
  headers: Record<string, string> = {}
) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", ...headers },
  })
}

function errorResponse(e: HttpError) {
  return json(
    { error: { code: e.code, message: e.message, fix: e.fix } },
    e.status
  )
}

async function body<T>(req: Request): Promise<T> {
  const text = await req.text()
  if (!text) return {} as T
  try {
    return JSON.parse(text) as T
  } catch {
    throw new HttpError(400, "bad_request", "The body is not JSON.")
  }
}

function signedIn(req: Request) {
  if (!auth) return true
  const cookie = req.headers.get("cookie") ?? ""
  const m = new RegExp(`${cookieName}=([^;]+)`).exec(cookie)
  return !!m && sessions.has(m[1])
}

function randomToken() {
  return Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString(
    "base64url"
  )
}

// The settings PATCH accepts: the keys of Settings but secrets, with their types.
const settingKinds: Record<
  string,
  "boolean" | "number" | "string" | "nullable-string" | string[]
> = (() => {
  const s = defaultSettings()
  const out: Record<
    string,
    "boolean" | "number" | "string" | "nullable-string" | string[]
  > = {}
  for (const [k, v] of Object.entries(s)) {
    if (k === "secrets") continue
    out[k] =
      typeof v === "boolean"
        ? "boolean"
        : typeof v === "number"
          ? "number"
          : "string"
  }
  out.micDeviceId = "nullable-string"
  out.copyLinkFrom = ["drive", "s3", "null"]
  out.captureMode = ["display", "window", "region"]
  out.codec = ["hevc", "h264"]
  out.outputScale = ["native", "p2160", "p1440", "p1080"]
  out.exportProfile = ["share", "web", "archive"]
  out.afterUpload = ["keep", "deleteRaw", "deleteLocal"]
  out.deleteRawAfterDays = ["null", "1", "3", "7", "14", "30"]
  return out
})()

// canonicalShortcut gives the server's form of a shortcut, "cmd+shift+r"
// (modifiers in the order cmd, shift, opt, ctrl), or null when it isn't one.
const shortcutKeys = new Set([
  ..."abcdefghijklmnopqrstuvwxyz0123456789",
  ...Array.from({ length: 12 }, (_, i) => `f${i + 1}`),
  "space",
  ..."-=[];',./\\`",
])
function canonicalShortcut(text: string): string | null {
  const parts = text
    .toLowerCase()
    .split("+")
    .map((p) => p.trim())
  const key = parts.pop() ?? ""
  const alias: Record<string, string> = {
    command: "cmd",
    option: "opt",
    alt: "opt",
    control: "ctrl",
  }
  const mods = new Set<string>()
  for (const p of parts) {
    const m = alias[p] ?? p
    if (!["cmd", "shift", "opt", "ctrl"].includes(m) || mods.has(m)) return null
    mods.add(m)
  }
  if (!shortcutKeys.has(key)) return null
  if (!mods.has("cmd") && !mods.has("opt") && !mods.has("ctrl")) return null
  return [
    ...["cmd", "shift", "opt", "ctrl"].filter((m) => mods.has(m)),
    key,
  ].join("+")
}

function patchSettings(patch: Record<string, unknown>) {
  const clean: Record<string, unknown> = { ...patch }
  delete clean.secrets
  for (const [k, v] of Object.entries(patch)) {
    if (k === "secrets") continue
    const kind = settingKinds[k]
    if (!kind)
      throw new HttpError(
        400,
        "bad_request",
        `There is no setting called ${k}.`
      )
    const ok = Array.isArray(kind)
      ? kind.includes(v === null ? "null" : String(v))
      : kind === "nullable-string"
        ? v === null || typeof v === "string"
        : typeof v === kind
    if (!ok)
      throw new HttpError(
        400,
        "bad_request",
        `${k} can't be ${JSON.stringify(v)}.`
      )
    if (k === "fps" && v !== 30 && v !== 60)
      throw new HttpError(400, "bad_request", "fps is 30 or 60.")
    if (k === "countdown" && ((v as number) < 0 || (v as number) > 10))
      throw new HttpError(400, "bad_request", "countdown is 0 to 10 seconds.")
    if (k === "zoomLevel" && ((v as number) < 1.2 || (v as number) > 3))
      throw new HttpError(400, "bad_request", "zoomLevel is 1.2 to 3.")
    if (
      k === "s3PresignHours" &&
      (!Number.isInteger(v) || (v as number) < 1 || (v as number) > 168)
    )
      throw new HttpError(400, "bad_request", "s3PresignHours is 1 to 168.")
    if (
      (k === "recordingsFolder" || (k === "rnnoiseModelPath" && v !== "")) &&
      !(v as string).startsWith("/")
    )
      throw new HttpError(400, "bad_request", `${k} must be an absolute path.`)
    if (k === "shortcutRecord" || k === "shortcutPause") {
      const c = canonicalShortcut(v as string)
      if (!c)
        throw new HttpError(
          400,
          "bad_request",
          `${k} can't be ${JSON.stringify(v)}.`,
          "Use ⌘, ⌥ or ⌃ with a letter, digit, F1–F12, space or punctuation."
        )
      clean[k] = c
    }
  }
  const record = (clean.shortcutRecord ??
    state.settings.shortcutRecord) as string
  const pause = (clean.shortcutPause ?? state.settings.shortcutPause) as string
  if (record === pause)
    throw new HttpError(
      400,
      "bad_request",
      "shortcutPause can't be the same as shortcutRecord."
    )
  // All or nothing: nothing above changed state.
  Object.assign(state.settings, clean)
  broadcast("settings", state.settings)
  return state.settings
}

function storage(): Storage {
  const local = state.items.filter((r) => !r.cloudOnly)
  const s = state.settings
  return {
    local: {
      usedBytes: local.reduce((a, r) => a + r.sizeBytes, 0),
      freeBytes: freeBytes,
      count: local.length,
      disk: disk(),
    },
    drive: s.uploadDrive
      ? {
          usedBytes: 41_800_000_000,
          limitBytes: 100_000_000_000,
          appBytes: 2_460_000_000,
          appCount: 14,
          level: driveLevel,
          typicalBytes: 1_480_000_000,
        }
      : null,
    s3: s.uploadS3 ? { usedBytes: 6_120_000_000, count: 37 } : null,
    errors: {},
  }
}

// media serves a file with Range support, so <video> can seek.
function serveFile(req: Request, path: string, type: string) {
  const file = Bun.file(path)
  const size = file.size
  const range = req.headers.get("range")
  const common = {
    "Content-Type": type,
    "Accept-Ranges": "bytes",
    "Cache-Control": "no-cache",
  }
  if (!range)
    return new Response(file, {
      headers: { ...common, "Content-Length": String(size) },
    })
  const m = /^bytes=(\d*)-(\d*)$/.exec(range)
  if (!m)
    return new Response(null, {
      status: 416,
      headers: { "Content-Range": `bytes */${size}` },
    })
  let start = m[1] ? Number(m[1]) : NaN
  let end = m[2] ? Number(m[2]) : size - 1
  if (Number.isNaN(start)) {
    start = Math.max(0, size - end)
    end = size - 1
  }
  if (start >= size || start > end)
    return new Response(null, {
      status: 416,
      headers: { "Content-Range": `bytes */${size}` },
    })
  end = Math.min(end, size - 1)
  return new Response(file.slice(start, end + 1), {
    status: 206,
    headers: {
      ...common,
      "Content-Range": `bytes ${start}-${end}/${size}`,
      "Content-Length": String(end - start + 1),
    },
  })
}

function events(req: Request, url: URL) {
  const micPreview = url.searchParams.get("micPreview") === "1"
  const id = nextClient++
  const enc = new TextEncoder()
  let ping: ReturnType<typeof setInterval>
  const stream = new ReadableStream({
    start(controller) {
      const write = (s: string) => {
        try {
          controller.enqueue(enc.encode(s))
        } catch {
          drop()
        }
      }
      const client: Client = {
        id,
        micPreview,
        send: (event, data) =>
          write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`),
        close: () => controller.close(),
      }
      clients.set(id, client)
      write(`retry: 1500\n\n`)
      client.send("hello", {
        state: state.recorder,
        permissions: state.permissions,
      })
      ping = setInterval(() => write(": ping\n\n"), 15_000)
      ensureMicTimer()
    },
    cancel() {
      drop()
    },
  })
  const drop = () => {
    clearInterval(ping)
    clients.delete(id)
    ensureMicTimer()
  }
  req.signal.addEventListener("abort", drop)
  return new Response(stream, {
    headers: {
      "Content-Type": "text/event-stream",
      "Cache-Control": "no-cache",
      Connection: "keep-alive",
      "X-Accel-Buffering": "no",
    },
  })
}

async function route(req: Request): Promise<Response> {
  const url = new URL(req.url)
  const path = url.pathname
  const method = req.method

  // ---- dev hooks
  if (path === "/__mock/reset" && method === "POST")
    return resetTo(state.scenario)
  if (path === "/__mock/scenario" && method === "POST") {
    const name = (url.searchParams.get("name") ?? "default") as Scenario
    if (!["default", "first-run", "empty"].includes(name))
      throw new HttpError(400, "bad_request", `No scenario ${name}.`)
    return resetTo(name)
  }
  if (path === "/__mock/token") {
    const t = randomToken()
    tokens.add(t)
    return json({ token: t, url: `/auth?t=${t}&next=/` })
  }

  // ---- access
  if (path === "/auth") {
    const t = url.searchParams.get("t") ?? ""
    const next = url.searchParams.get("next") ?? "/"
    if (!tokens.has(t))
      return new Response(
        "That sign-in link has expired. Open MacRec from the menu bar again.",
        { status: 401 }
      )
    if (t !== "dev") tokens.delete(t)
    const session = randomToken()
    sessions.add(session)
    const to = next.startsWith("/") && !next.startsWith("//") ? next : "/"
    return new Response(null, {
      status: 302,
      headers: {
        Location: to,
        "Set-Cookie": `${cookieName}=${session}; HttpOnly; SameSite=Strict; Path=/`,
      },
    })
  }
  if (!signedIn(req)) {
    if (path.startsWith("/api/") || path.startsWith("/media/"))
      throw new HttpError(
        401,
        "unauthorized",
        "Open MacRec from the menu bar to sign in.",
        null
      )
    return new Response(
      "<!doctype html><p>Open MacRec from the menu bar to sign in.</p>",
      { status: 401, headers: { "Content-Type": "text/html" } }
    )
  }

  // ---- media
  let m = /^\/media\/([^/]+)\/(final|raw|stream|thumb\.jpg|log)$/.exec(path)
  if (m) {
    const r = find(m[1])
    if (!r) throw new HttpError(404, "not_found", "There is no such recording.")
    switch (m[2]) {
      case "final":
        if (!r.hasFinal)
          throw new HttpError(
            404,
            "not_found",
            "This recording has no export yet."
          )
        return serveFile(req, sample, "video/mp4")
      case "raw":
        if (!r.hasRaw)
          throw new HttpError(
            404,
            "not_found",
            "The raw capture is not on this Mac."
          )
        return serveFile(req, sample, "video/mp4")
      case "stream":
        if (!r.cloudOnly)
          throw new HttpError(
            404,
            "not_found",
            "This recording is on this Mac."
          )
        return serveFile(req, sample, "video/mp4")
      case "thumb.jpg":
        if (!r.media.thumb)
          throw new HttpError(
            404,
            "not_found",
            "This recording has no thumbnail."
          )
        return serveFile(
          req,
          join(mediaDir, `thumb-${thumbOf(r.id)}.jpg`),
          "image/jpeg"
        )
      case "log":
        if (!r.media.log)
          throw new HttpError(404, "not_found", "There is no processing log.")
        return new Response(failedLog, {
          headers: { "Content-Type": "text/plain; charset=utf-8" },
        })
    }
  }

  if (!path.startsWith("/api/"))
    throw new HttpError(
      404,
      "not_found",
      "The mock serves only /api, /media and /auth.",
      "Open the Vite dev server instead."
    )

  // ---- API
  if (path === "/api/events" && method === "GET") return events(req, url)
  if (path === "/api/about" && method === "GET")
    return json({
      ...about(port),
      ffmpeg: state.ffmpeg ? about(port).ffmpeg : null,
    })
  if (path === "/api/state" && method === "GET") return json(state.recorder)
  m = /^\/api\/record\/(start|stop|pause|resume|cancel)$/.exec(path)
  if (m && method === "POST") {
    switch (m[1]) {
      case "start": {
        const b = await body<{ mode?: CaptureMode }>(req)
        startRecording(b.mode ?? state.settings.captureMode)
        break
      }
      case "stop":
        stopRecording()
        break
      case "pause":
        if (state.recorder.phase === "recording")
          setRecorder({ phase: "paused" })
        ensureMicTimer()
        break
      case "resume":
        if (state.recorder.phase === "paused")
          setRecorder({ phase: "recording" })
        ensureMicTimer()
        break
      case "cancel":
        cancelCountdown()
        break
    }
    return json(state.recorder)
  }
  if (path === "/api/sources" && method === "GET") return json(sources())
  if (path === "/api/permissions" && method === "GET")
    return json(state.permissions)
  m = /^\/api\/permissions\/(screen|microphone|camera)\/request$/.exec(path)
  if (m && method === "POST") {
    const kind = m[1] as keyof Permissions
    const was = state.permissions[kind]
    // macOS asks once; after a "no" only System Settings can change it.
    const opened = was === "denied" || kind === "screen"
    setTimeout(() => {
      state.permissions = { ...state.permissions, [kind]: "granted" }
      broadcast("permissions", state.permissions)
    }, 1500)
    return json({
      permissions: state.permissions,
      openedSystemSettings: opened,
    })
  }
  if (path === "/api/settings") {
    if (method === "GET") return json(state.settings)
    if (method === "PATCH") return json(patchSettings(await body(req)))
  }
  if (path === "/api/secrets/s3" && method === "PUT") {
    const b = await body<{ secret?: string }>(req)
    if (typeof b.secret !== "string")
      throw new HttpError(400, "bad_request", "secret is missing.")
    state.settings.secrets.s3Secret = b.secret !== ""
    broadcast("settings", state.settings)
    return json({ s3Secret: state.settings.secrets.s3Secret })
  }
  if (path === "/api/secrets/drive" && method === "PUT") {
    const b = await body<{ clientSecret?: string }>(req)
    if (typeof b.clientSecret !== "string")
      throw new HttpError(400, "bad_request", "clientSecret is missing.")
    state.settings.secrets.driveClientSecret = b.clientSecret !== ""
    broadcast("settings", state.settings)
    return json({ driveClientSecret: state.settings.secrets.driveClientSecret })
  }
  // Tabs say whether they're busy; the mock has no menu bar, so it only accepts.
  if (/^\/api\/pages\/[\w-]{1,64}$/.test(path) && method === "PUT")
    return new Response(null, { status: 204 })
  if ((path === "/api/open" || path === "/api/navigated") && method === "POST")
    return new Response(null, { status: 204 })
  if (path === "/api/drive/connect" && method === "POST") {
    if (driveSignIn)
      throw new HttpError(
        409,
        "busy",
        "A Google sign-in is already open.",
        "Finish it in the browser tab that opened."
      )
    if (
      !state.settings.driveClientId ||
      !state.settings.secrets.driveClientSecret
    )
      throw new HttpError(
        409,
        "not_configured",
        "Google Drive needs an OAuth client ID and secret first.",
        "Fill them in above, then connect."
      )
    // A client ID with "fail" in it fails, to try the error toast.
    const fails = state.settings.driveClientId.includes("fail")
    driveSignIn = setTimeout(() => {
      driveSignIn = undefined
      if (!fails) {
        state.settings.secrets.driveConnected = true
        broadcast("settings", state.settings)
      }
      broadcast(
        "driveConnect",
        fails
          ? {
              ok: false,
              message: "Google refused the sign-in: invalid_client.",
            }
          : { ok: true, message: "MacRec can upload to your Drive now." }
      )
    }, 2000)
    return json({ started: true })
  }
  if (path === "/api/drive/disconnect" && method === "POST") {
    state.settings.secrets.driveConnected = false
    broadcast("settings", state.settings)
    return json(state.settings)
  }
  m = /^\/api\/test\/(s3|drive)$/.exec(path)
  if (m && method === "POST") {
    await Bun.sleep(700)
    const s = state.settings
    if (m[1] === "s3") {
      if (!s.s3Bucket || !s.s3AccessKey || !s.secrets.s3Secret)
        return json({
          ok: false,
          message: "Fill in the bucket, access key and secret first.",
        })
      return json({
        ok: true,
        message: `Connected to ${s.s3Bucket}: wrote and deleted a test file.`,
      })
    }
    if (!s.secrets.driveConnected)
      return json({ ok: false, message: "Not signed in to Google Drive." })
    return json({
      ok: true,
      message: "Connected to Google Drive as you@example.com.",
    })
  }
  if (path === "/api/agents" && method === "GET")
    return json(agents(state.settings.agentsEnabled))
  {
    const m = /^\/api\/agents\/([^/]+)\/disconnect$/.exec(path)
    if (m && method === "POST") {
      const a = agents(state.settings.agentsEnabled)
      if (!a.connected.some((x) => x.id === m[1]))
        throw new HttpError(404, "not_found", "That agent isn't connected.")
      const after = {
        ...a,
        connected: a.connected.filter((x) => x.id !== m[1]),
      }
      broadcast("agents", after)
      return json(after)
    }
  }
  if (path === "/api/storage" && method === "GET") return json(storage())
  if (path === "/api/storage/cleanup" && method === "GET")
    return json(cleanupOffer())
  if (path === "/api/storage/cleanup" && method === "POST") {
    const b = await body<{
      deleteLocal?: string[]
      deleteRaw?: string[]
      deleteDrive?: string[]
      temp?: boolean
    }>(req)
    if (
      !b.deleteLocal?.length &&
      !b.deleteRaw?.length &&
      !b.deleteDrive?.length &&
      !b.temp
    )
      throw new HttpError(400, "bad_request", "Nothing was picked to delete.")
    const offer = cleanupOffer()
    let freed = 0
    for (const id of b.deleteLocal ?? []) {
      const r = state.items.find((x) => x.id === id)
      const o = offer.uploaded.find((x) => x.id === id)
      if (!r || !o)
        throw new HttpError(
          400,
          "bad_request",
          "That recording isn't uploaded, so its local copy stays."
        )
      freed += o.bytes
      Object.assign(r, { cloudOnly: true, hasFinal: false, hasRaw: false })
      broadcast("recording", r)
    }
    for (const id of b.deleteRaw ?? []) {
      const r = state.items.find((x) => x.id === id)
      const o = offer.raws.find((x) => x.id === id)
      if (!r || !o)
        throw new HttpError(
          400,
          "bad_request",
          "That recording has no export, so its raw capture stays."
        )
      freed += o.bytes
      Object.assign(r, { hasRaw: false })
      broadcast("recording", r)
    }
    let freedDrive = 0
    for (const id of b.deleteDrive ?? []) {
      const r = state.items.find((x) => x.id === id)
      const o = offer.driveCopies.find((x) => x.id === id)
      if (!r || !o || b.deleteLocal?.includes(id))
        throw new HttpError(
          400,
          "bad_request",
          "Pick the local copy or the Drive copy, not both."
        )
      freedDrive += o.bytes
      delete r.links.drive
      broadcast("recording", r)
    }
    if (b.temp) {
      freed += offer.temp.bytes
      state.tempCleared = true
    }
    return json(cleanupOffer(freed, b.deleteDrive?.length ? freedDrive : null))
  }
  m = /^\/api\/folders\/(recordings|support)\/(reveal|choose)$/.exec(path)
  if (m && method === "POST") {
    if (m[2] === "reveal") return json({ ok: true })
    if (m[1] !== "recordings")
      throw new HttpError(
        404,
        "not_found",
        "Only the recordings folder can be chosen."
      )
    await Bun.sleep(400)
    const p = "/Users/you/Movies/Screen recordings"
    patchSettings({ recordingsFolder: p })
    return json({ path: p })
  }
  if (path === "/api/library" && method === "GET")
    return json({ items: state.items })
  const tr = await transcriptRoutes(req, path, method)
  if (tr) return tr
  m = /^\/api\/library\/([^/]+)$/.exec(path)
  if (m) {
    const r = find(m[1])
    if (!r) throw new HttpError(404, "not_found", "There is no such recording.")
    if (method === "GET") return json(r)
    if (method === "PATCH") {
      const b = await body<{
        title?: string
        starred?: boolean
        trim?: { start: number; end: number } | null
      }>(req)
      for (const k of Object.keys(b))
        if (!["title", "starred", "trim"].includes(k))
          throw new HttpError(400, "bad_request", `${k} can't be changed.`)
      if (
        b.title !== undefined &&
        (typeof b.title !== "string" || !b.title.trim())
      )
        throw new HttpError(400, "bad_request", "A title can't be empty.")
      if (b.starred !== undefined && typeof b.starred !== "boolean")
        throw new HttpError(400, "bad_request", "starred is true or false.")
      if (
        b.trim &&
        !(
          typeof b.trim.start === "number" &&
          typeof b.trim.end === "number" &&
          b.trim.start >= 0 &&
          b.trim.end > b.trim.start &&
          b.trim.end <= r.duration
        )
      )
        throw new HttpError(
          400,
          "bad_request",
          "trim must be within the recording, with its end after its start."
        )
      const patch: Partial<Recording> = {}
      if (b.title !== undefined) patch.title = b.title.trim()
      if (b.starred !== undefined) patch.starred = b.starred
      if (b.trim !== undefined) patch.trim = b.trim
      return json(change(r, patch))
    }
    if (method === "DELETE") {
      if (state.jobs.has(r.id) || isBusyStatus(r))
        throw new HttpError(
          409,
          "busy",
          "This recording is being worked on.",
          "Cancel it first, then delete it."
        )
      state.items = state.items.filter((x) => x.id !== r.id)
      broadcast("removed", { id: r.id })
      return new Response(null, { status: 204 })
    }
  }
  m =
    /^\/api\/library\/([^/]+)\/(process|upload|download|cancel|reveal|copy-link|delete-cloud)$/.exec(
      path
    )
  if (m && method === "POST") {
    const r = find(m[1])
    if (!r) throw new HttpError(404, "not_found", "There is no such recording.")
    const busy = state.jobs.has(r.id) || isBusyStatus(r)
    switch (m[2]) {
      case "process": {
        if (busy)
          throw new HttpError(
            409,
            "busy",
            "This recording is already being worked on.",
            "Wait for it, or cancel it first."
          )
        const b = await body<{
          skipRnnoise?: boolean
          profile?: ExportProfile
        }>(req)
        process(r, b)
        break
      }
      case "upload": {
        if (busy)
          throw new HttpError(
            409,
            "busy",
            "This recording is already being worked on.",
            "Wait for it, or cancel it first."
          )
        const b = await body<{ destinations?: Destination[] }>(req)
        upload(r, b.destinations)
        break
      }
      case "download":
        if (!r.cloudOnly)
          throw new HttpError(
            400,
            "bad_request",
            "This recording is already on this Mac."
          )
        runJob(r, "downloading", 5, () =>
          change(r, {
            status: "uploaded",
            cloudOnly: false,
            hasFinal: true,
            sizeBytes: Math.round(r.duration * 120_000),
            media: media(r.id, { final: true }),
          })
        )
        break
      case "cancel":
        stopJob(r.id)
        change(r, {
          status: r.hasFinal
            ? Object.keys(r.links).length
              ? "uploaded"
              : "processed"
            : r.cloudOnly
              ? "uploaded"
              : "recorded",
          progress: 0,
        })
        break
      case "reveal":
        if (r.cloudOnly)
          throw new HttpError(
            400,
            "bad_request",
            "This recording has no files on this Mac.",
            "Download it first."
          )
        break
      case "copy-link":
        if (!r.shareLink)
          throw new HttpError(
            400,
            "bad_request",
            "This recording has no link yet.",
            "Upload it first."
          )
        break
      case "delete-cloud":
        if (busy)
          throw new HttpError(
            409,
            "busy",
            "This recording is being worked on.",
            "Cancel it first."
          )
        if (r.cloudOnly)
          throw new HttpError(
            400,
            "bad_request",
            "This is the only copy. Delete the recording instead."
          )
        if (!Object.keys(r.links).length)
          throw new HttpError(
            400,
            "bad_request",
            "This recording has no uploaded copies."
          )
        change(r, {
          links: {},
          shareLink: null,
          status: r.hasFinal ? "processed" : "recorded",
        })
        break
    }
    return json(r)
  }
  throw new HttpError(404, "not_found", `No route ${method} ${path}.`)
}

function resetTo(name: Scenario) {
  for (const t of state.jobs.values()) clearInterval(t)
  clearInterval(recTimer)
  state = fresh(name)
  ensureMicTimer()
  broadcast("hello", { state: state.recorder, permissions: state.permissions })
  broadcast("settings", state.settings)
  return json({ scenario: name })
}

// Permissions are checked every 2 s while a client is connected (the app
// does the same); here they change only by request.

try {
  Bun.serve({
    port,
    hostname: "127.0.0.1",
    idleTimeout: 0,
    async fetch(req) {
      try {
        return await route(req)
      } catch (e) {
        if (e instanceof HttpError) return errorResponse(e)
        console.error(e)
        return errorResponse(
          new HttpError(
            500,
            "internal",
            e instanceof Error ? e.message : String(e)
          )
        )
      }
    },
  })
  console.log(
    `MacRec mock API on http://127.0.0.1:${port}${auth ? ` (sign in: /auth?t=dev)` : ""}`
  )
} catch (e) {
  if ((e as { code?: string }).code === "EADDRINUSE") {
    console.log(
      `MacRec mock: port ${port} is taken; using the mock that is already running there.`
    )
  } else throw e
}
