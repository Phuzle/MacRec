# MacRec local API (v1)

The contract between the app's built-in server (phase 2 of `docs/plans/overhaul.md`) and the web UI
in `web/` (phase 3). Both sides build to this file; change it here first, in the same pull request
as the code that needs the change. `GET /api/about` returns `apiVersion: 1`.

## Basics

- Server: Hummingbird 2 inside the app, `127.0.0.1` only. Default port `7341`; if taken, the next
  free one up to `7360`. The port in use is in `GET /api/about` and in the app's menu.
- Web assets: `MacRec.app/Contents/Resources/web` (the built `web/dist`). `MACREC_WEB_DIR=<path>`
  overrides it (for development). The UI routes in the browser (`/`, `/recordings/:id`,
  `/settings`, `/settings/:section`, `/welcome`): any `GET` outside `/api`, `/media` and `/auth`
  that is not a file in the web folder answers `index.html` (after the session check), so links
  and reloads work. A missing file under `/assets/` is still `404`.
- JSON everywhere, `camelCase` keys, dates as ISO 8601 strings in UTC, durations in seconds
  (number), sizes in bytes (number). Missing optional values are `null`, never left out.
- Errors: HTTP 4xx/5xx with `{ "error": { "code": string, "message": string, "fix": string | null } }`.
  `message` is plain words for the user; `fix` says what to do, if anything.
  Codes used: `unauthorized`, `forbidden_host`, `forbidden_origin`, `not_found`, `bad_request`,
  `busy` (a job is already running for that item), `permission_missing`, `not_configured`, `internal`.
  HTTP status by code: `unauthorized` 401; `forbidden_host`, `forbidden_origin`, `permission_missing` 403;
  `not_found` 404; `bad_request` 400; `busy`, `not_configured` 409; `internal` 500. Unknown routes are
  `404 not_found` (JSON, also for unknown `/media` paths).
- Recording ids are lowercase UUIDs in JSON and URLs; routes accept either case.

## Access

1. "Open MacRec" in the menu makes a one-time token (32 random bytes, base64url, valid 60 s, single
   use) and opens `http://127.0.0.1:<port>/auth?t=<token>&next=/<path>`.
2. `GET /auth` checks the token, sets `macrec_session=<random 32 bytes>; HttpOnly; SameSite=Strict; Path=/; Max-Age=2592000`,
   then `302` to `next` (only same-origin paths starting with `/`). A session lasts 30 days after it
   was last used, across browser and app restarts: the server keeps only SHA-256 hashes of session
   values, in `web-sessions.json` (mode 0600) in the support folder. When a use moves the expiry
   (at most once a day), that response sets the cookie again with a fresh `Max-Age`, so the browser
   keeps it as long as the server does. After the app restarts, the
   web UI's event stream reconnects by itself with the same cookie.
3. Every other route needs the cookie, or answers `401 unauthorized` (pages: a small HTML page
   saying "Open MacRec from the menu bar to sign in").
4. `Host` must be `127.0.0.1:<port>`, `localhost:<port>` or `macrec.localhost:<port>`, otherwise
   `403 forbidden_host`. `POST`/`PUT`/`PATCH`/`DELETE` need an `Origin` matching the `Host`,
   and so does any request that sends an `Origin` (another local page's `fetch` or `EventSource`),
   otherwise `403 forbidden_origin`. No CORS headers.
5. Development only (DEBUG builds, never release builds): `MACREC_DEV_ORIGIN=http://localhost:5173`
   also allows that origin, so the Vite dev server can proxy to a running app. Its host
   (`localhost:5173`) is then also an allowed `Host`, so the proxy works with or without `changeOrigin`.
6. Development: `MacRec --print-web-url` prints a sign-in link on stdout once the server listens (for
   `curl` or a browser). With it, pages the app would open (Open MacRec, Settings…, the first-run
   Welcome) are printed as sign-in links instead of opened, and a server that can't start is
   printed instead of shown in an alert. `MACREC_PROFILE=<name>` keeps settings, the library and Keychain secrets apart
   from the normal app's, so a test build can't touch real data.

## Types (TypeScript notation)

```ts
type RecStatus = "recorded" | "processing" | "processed" | "uploading" | "uploaded" | "failed" | "downloading";
type Destination = "drive" | "s3";

interface Recording {
  id: string;                  // UUID
  createdAt: string;
  title: string;
  duration: number;
  status: RecStatus;
  progress: number;            // 0...1, meaningful while busy
  error: string | null;
  note: string | null;         // e.g. echo-cancellation result, "RNNoise skipped: ..."
  starred: boolean;
  hasMic: boolean;
  hasSystem: boolean;
  hasFinal: boolean;           // exported file exists on this Mac
  hasRaw: boolean;             // raw capture exists on this Mac
  cloudOnly: boolean;          // no local files; play from the cloud
  sizeBytes: number;           // the best local file, 0 when cloud-only
  trim: { start: number; end: number } | null;
  links: Partial<Record<Destination, string>>;
  shareLink: string | null;    // the link that gets copied
  transcript: TranscriptInfo | null;   // null = never transcribed
  startedBy: { app: string; client: string | null } | null;   // an AI agent or the macrec command asked for it (docs/site/agents.md):
                               // app = the program as macOS identifies it, client = the name it gave itself; null = made here
  media: {
    final: string | null;      // "/media/<id>/final?v=<mtime ms>" when hasFinal; v changes when the file is replaced
    raw: string | null;        // "/media/<id>/raw" when hasRaw
    stream: string | null;     // "/media/<id>/stream" when cloudOnly and streamable
    thumb: string | null;      // "/media/<id>/thumb.jpg"; null when there's no local file and no cached thumbnail
    log: string | null;        // "/media/<id>/log" when process.log exists
    captions: string | null;   // "/api/library/<id>/transcript.vtt?v=<versions>" when there's a transcript; add &media=
  };
}

type TranscriptStatus = "queued" | "downloading" | "transcribing" | "done" | "failed";
interface TranscriptInfo {
  status: TranscriptStatus;    // "downloading": macOS is fetching the language's speech model
  progress: number;            // 0...1 while downloading or transcribing
  error: string | null;        // why it failed. Also set with "done": the subtitles couldn't go into the export,
                               // transcribing again failed (the earlier transcript stays in use), or transcribing
                               // after the recording failed and the live captions were kept instead
  languages: string[];         // BCP-47, e.g. ["en-US"]
  segmentCount: number;
  engine: string | null;       // "apple"
}

// transcript.json, as sent. Times are seconds of the raw capture (not the export).
// Live captions are saved while recording as transcript.live.json, in the same format (model "SpeechTranscriber
// (live)"). After the recording, the transcript made from the raw capture replaces it; with transcribe off (or if
// that fails), it becomes transcript.json. The API only ever serves transcript.json.
interface Transcript {
  engine: string;
  model: string | null;
  languages: string[];
  createdAt: string;
  edited: boolean;             // changed by hand since it was made
  segments: {
    id: string;
    start: number;
    end: number;
    text: string;
    speaker: "you" | "others"; // you = the microphone, others = system audio
    language: string | null;
    confidence: number | null; // 0...1
    words: { start: number; end: number; text: string }[];   // [] when unknown (or after an edit)
  }[];
  exportKept: { start: number; end: number }[] | null;   // the raw parts in the export (local or streamed), in order.
                               // null: no export, or an old export with silences cut whose parts weren't stored
}

interface Transcription {      // GET /api/transcription
  available: boolean;          // false before macOS 26, or when the engine is missing
  reason: string | null;       // why not, in words ("Transcripts need macOS 26 or newer.")
  automatic: string | null;    // the language "Automatic" uses on this Mac
  languages: { id: string; name: string; installed: boolean }[];   // installed: the model is on this Mac
}

type RecorderPhase = "idle" | "countdown" | "recording" | "paused" | "finishing";
interface RecorderState {
  phase: RecorderPhase;
  countdown: number | null;    // seconds left while phase == "countdown"
  elapsed: number;
  elapsedText: string;         // "04:07" or "1:04:07", same text as the menu bar and HUD
  lastError: string | null;
  mic: { level: number; warning: string | null };   // level 0...1
  storage: Disk | null;        // room left for recording; null until the first reading
  liveExport: {                // export while recording, during a recording; null when it isn't used for this one
    status: "working" | "waiting" | "upToDate";
    text: string | null;       // "Exporting as you go" / "Export waiting (the Mac is busy)"
    doneSeconds: number;       // seconds of the recording already exported
  } | null;
}

// Room left on the recordings folder's volume. While recording: at the recording's write rate, read every 5 s.
// Otherwise: at a guess for a recording of the main display with the current settings, read every minute.
interface Disk {
  freeBytes: number;
  reserveBytes: number;        // kept back to finish the recording (moov, export, transcript); at least 1 GB
  level: "ok" | "low" | "veryLow" | "full";   // low: under 15 min or under 5 GB free; veryLow: under 5 min;
                               // full: under 1 min or at the reserve. A recording stops and is saved; Record is refused.
  minutesLeft: number | null;  // above the reserve, at that rate; null when the rate is unknown
}

type Permission = "granted" | "denied" | "unknown";
interface Permissions { screen: Permission; microphone: Permission; camera: Permission }

interface Sources {
  displays: { id: number; name: string; width: number; height: number }[];
  windows: { id: number; app: string; title: string }[];
  mics: { id: string; name: string; isDefault: boolean }[];
  cameras: { id: string; name: string }[];
}

interface Settings {
  // Recording
  captureMode: "display" | "window" | "region";
  fps: 30 | 60;
  codec: "hevc" | "h264";
  outputScale: "native" | "p2160" | "p1440" | "p1080";
  countdown: number;             // 0...10
  showCursor: boolean;
  clickHighlight: boolean;
  cameraBubble: boolean;
  // Audio
  recordSystemAudio: boolean;
  recordMic: boolean;
  micDeviceId: string | null;    // null = system default
  liveCleanMic: boolean;
  echoCancel: boolean;
  cleanAudio: boolean;
  rnnoiseEnabled: boolean;       // "RNNoise (experimental)", default false
  rnnoiseModelPath: string;      // "" = the bundled model when rnnoiseEnabled
  normalizeLoudness: boolean;
  trimSilence: boolean;
  hardwareEncode: boolean;       // Share and Web with VideoToolbox (h264_videotoolbox) instead of x264; default false
  liveExport: boolean;           // encode the video while recording (not yet with autoZoom); default true
  liveExportOnlyOnPower: boolean; // live export waits on battery; default false
  mixToSingleTrack: boolean;
  // Auto-zoom
  autoZoom: boolean;
  zoomLevel: number;             // 1.2...3
  zoomOnlyBursts: boolean;
  // Export
  autoProcess: boolean;
  exportProfile: "share" | "web" | "archive";
  // Uploads
  uploadDrive: boolean;
  uploadS3: boolean;
  autoUpload: boolean;
  afterUpload: "keep" | "deleteRaw" | "deleteLocal";
  confirmDelete: boolean;
  copyLinkOnUpload: boolean;
  copyLinkFrom: Destination | null;
  s3Endpoint: string;
  s3Region: string;
  s3Bucket: string;
  s3Prefix: string;
  s3AccessKey: string;
  s3PathStyle: boolean;
  s3PublicBase: string;
  s3PresignHours: number;
  driveClientId: string;
  driveFolderId: string;
  driveShareAnyone: boolean;
  // Shortcuts ("cmd+shift+r" style; keys: cmd, shift, opt, ctrl, then one key). At least one of cmd, opt,
  // ctrl. Keys: a-z, 0-9, f1-f12, space, - = [ ] ; ' , . / \ `. Stored and returned in that canonical order
  // ("shift+cmd+R" comes back as "cmd+shift+r"). Changing one re-registers the global shortcut at once.
  shortcutRecord: string;
  shortcutPause: string;
  // Transcripts (macOS 26+; ignored before)
  transcribe: boolean;           // transcribe new recordings after export; default true
  transcribeLanguage: string | null;   // BCP-47; null = Automatic (the Mac's language)
  transcribeTracks: "both" | "voice" | "system";   // also which tracks the live captions hear
  liveCaptions: boolean;         // captions in the HUD while recording, in transcribeLanguage; default false. Takes
                                 // effect at once, also mid-recording. Saved as transcript.live.json (see Transcript)
  // AI agents
  agentsEnabled: boolean;        // AI agents (MCP) and the macrec command may ask to record or upload; default false.
                                 // Each request still needs a click in the approval overlay on the Mac
  // Storage
  deleteRawAfterDays: number | null;   // 1...365: delete a raw capture that many days after recording, once exported; null = never (default)
  // App
  launchAtLogin: boolean;
  notifyWhenDone: boolean;
  recordingsFolder: string;      // absolute path
  onboarded: boolean;
  // Read-only: present in GET, ignored in PATCH
  secrets: { s3Secret: boolean; driveClientSecret: boolean; driveConnected: boolean };
}

interface Storage {
  local: { usedBytes: number; freeBytes: number; count: number; disk: Disk | null };
  drive: {
    usedBytes: number; limitBytes: number | null; appBytes: number; appCount: number;
    level: "ok" | "low" | "full";  // full: a typical recording (typicalBytes, the largest of the last ten) won't fit, or 98% used;
                                   // low: room for fewer than three, or 90% used; always ok without a limit
    typicalBytes: number;
  } | null; // null when off
  s3: { usedBytes: number; count: number } | null;
  errors: Partial<Record<Destination, string>>;
}

// GET /api/storage/cleanup: what "Free up space" offers, biggest first.
interface Cleanup {
  uploaded: CleanupItem[];     // uploaded recordings with local files: those files can go (they play from the cloud)
  raws: CleanupItem[];         // raw captures of recordings that have an export
  driveCopies: CleanupItem[];  // Google Drive copies of recordings still on this Mac (never the only copy)
  temp: { bytes: number; count: number };   // work files left by exports and transcripts that didn't finish
  freedBytes: number | null;   // in the answer to POST: what was freed on this Mac
  freedDriveBytes: number | null; // and in Google Drive (null when no Drive copy was picked)
}
interface CleanupItem { id: string; title: string; bytes: number; createdAt: string }

interface About {
  apiVersion: 1;
  version: string;               // CFBundleShortVersionString
  ffmpeg: { path: string; version: string } | null;
  folders: { recordings: string; support: string };
  port: number;
  docs: "https://docs.phuzle.com/macrec";
}
```

```ts
interface Agents {                 // GET /api/agents: Settings › AI agents
  enabled: boolean;                // Settings.agentsEnabled
  command: string;                 // adds MacRec to Claude Code: "claude mcp add --scope user macrec -- <executable> --mcp"
  executable: string;              // the app's executable; run with --mcp by other MCP clients, or linked as `macrec`
  connected: {
    id: string;
    app: string;                   // the program that started `MacRec --mcp`, as macOS identifies it
    detail: string;                // "signed by Anthropic PBC · in Terminal"
    signed: boolean;
    client: string | null;         // the name it gave itself (MCP clientInfo), a claim
    since: string;
    allowedUntilDisconnect: boolean;
    recording: boolean;            // the current recording is this agent's
  }[];
  activity: {                      // newest first, the last 50 (200 are kept in agents-log.json)
    at: string;
    app: string;
    client: string | null;
    action: "connected" | "record" | "upload" | "stopped";
    outcome: string;               // "allowed once", "allowed until it disconnects", "denied", "not answered", ...
    detail: string | null;
  }[];
}
```

The agents themselves don't use this API: they talk MCP to `MacRec --mcp`, which connects to a Unix
socket in the support folder (`agents.sock`, mode 0600). See [the agents page](site/agents.md) for
the tools and the approval rules.

## Routes

| Method and path | Body | Answer |
| --- | --- | --- |
| `GET /api/about` | | `About` |
| `GET /api/state` | | `RecorderState` |
| `POST /api/record/start` | `{ mode?: "display"\|"window"\|"region", displayId?: number, windowId?: number }` | `RecorderState`. `region` always opens the native region picker. With `storage.level` `full`, it doesn't start and `lastError` says why. |
| `POST /api/record/{stop,pause,resume,cancel}` | | `RecorderState` (`cancel` = cancel the countdown) |
| `GET /api/sources` | | `Sources` |
| `GET /api/permissions` | | `Permissions` |
| `POST /api/permissions/{screen,microphone,camera}/request` | | `{ permissions: Permissions, openedSystemSettings: boolean }`. `unknown`: shows the macOS prompt; `denied`: opens the right page of System Settings; `granted`: nothing. Screen access usually needs a relaunch before it reads as granted. |
| `GET /api/settings` | | `Settings` |
| `PATCH /api/settings` | any subset of `Settings` | `Settings`; unknown keys or bad values → `400 bad_request` naming the key. All or nothing. Checked: `fps` 30 or 60, `countdown` 0–10, `zoomLevel` 1.2–3, `s3PresignHours` 1–168, enums by slug, paths absolute (`rnnoiseModelPath` may be `""`), the two shortcuts different. `secrets` is ignored. `recordingsFolder` is created if missing (400 if it can't be); a refused `launchAtLogin` is `500 internal` with a `fix`. |
| `PUT /api/secrets/s3` | `{ secret: string }` (`""` clears it) | `{ s3Secret: boolean }` |
| `PUT /api/secrets/drive` | `{ clientSecret: string }` | `{ driveClientSecret: boolean }` |
| `PUT /api/pages/:id` | `{ busy: boolean }` | `204`. The page (id from `GET /api/events?page=<id>`, letters, digits and `-`, up to 64) is in the middle of something (a dialog, an unsaved trim, a title being typed, Welcome's test recording) or not. "Open MacRec" skips busy pages. |
| `POST /api/open` | `{ path: string }` | `204`; opens `path` in a new, signed-in tab. A busy page that still got `navigate` sends it here. |
| `POST /api/navigated` | `{ nonce: string }` | `204`; the page confirms a `navigate` (whether it showed the page or sent it to `POST /api/open`). `404` for an unknown or expired nonce. |
| `POST /api/drive/connect` | | `{ started: true }`; opens Google sign-in in the browser; `settings` and `driveConnect` events when done. `409 not_configured` without a client ID, `409 busy` while a sign-in is already open. |
| `POST /api/drive/disconnect` | | `Settings` |
| `POST /api/test/{s3,drive}` | | `{ ok: boolean, message: string }` |
| `GET /api/storage` | | `Storage` |
| `GET /api/storage/cleanup` | | `Cleanup`. Recordings with a job running are left out. |
| `POST /api/storage/cleanup` | `{ deleteLocal?: string[], deleteRaw?: string[], deleteDrive?: string[], temp?: boolean }` | `Cleanup` after the deletion, with `freedBytes` (and `freedDriveBytes`). `deleteLocal` deletes an uploaded recording's local files (it becomes cloud-only); `deleteRaw` deletes the raw capture of a recording with an export; `deleteDrive` deletes the Google Drive copy (and its caption files) of a recording still on this Mac, for good, not to Drive's trash; `temp` deletes the work files. An id in both `deleteLocal` and `deleteDrive` is a `400`; Drive copies are checked before anything is deleted. Each id is checked again: `400` if it isn't uploaded / has no export, or nothing was picked; `404` for an unknown id; `409 busy` while a job runs for it. Nothing is deleted unless asked. |
| `POST /api/folders/recordings/choose` | | `{ path: string \| null }`; opens the native folder picker on the Mac (MacRec comes to the front), `null` if cancelled; the choice becomes `recordingsFolder` and a `settings` event follows a change. `400 bad_request` if the folder can't be used. |
| `POST /api/folders/{recordings,support}/reveal` | | `{ ok: true }`; shows the folder in Finder |
| `GET /api/library` | | `{ items: Recording[] }`, newest first |
| `GET /api/library/:id` | | `Recording` |
| `PATCH /api/library/:id` | `{ title?: string, starred?: boolean, trim?: { start, end } \| null }` | `Recording`. `title` non-empty; `trim` in seconds of the raw capture, `0 ≤ start < end ≤ duration`. Other keys → `400`. Trim takes effect on the next `process`. |
| `POST /api/library/:id/process` | `{ skipRnnoise?: boolean, profile?: "share"\|"web"\|"archive" }` | `Recording` (job started, `status: "processing"`). `profile` applies to this run only. `409 busy` if a job is running; `400` if the raw capture isn't on this Mac; `409 not_configured` without ffmpeg. |
| `POST /api/library/:id/upload` | `{ destinations?: Destination[] }` | `Recording`. Default: every destination on in Settings. `409 not_configured` when none is on or one isn't set up; `409 busy`. |
| `POST /api/library/:id/{download,cancel,reveal,copy-link}` | | `Recording`. `copy-link` puts `shareLink` on the Mac's clipboard (`400` when there's none); `reveal` shows the file in Finder (`400` when cloud-only); `download` needs a stored cloud id (`400`); `cancel` is a no-op when idle. |
| `POST /api/library/:id/delete-cloud` | | `Recording`; deletes the uploaded copies and clears `links` (and `shareLink`), keeps the local files. `400 bad_request` when the item is cloud-only (use `DELETE ?cloud=1`) or has no uploaded copies. Same error rules as `DELETE ?cloud=1`: `409 busy` while a job runs; if a cloud delete fails, `500 internal` and the copies that failed stay in `links`, with `error` set. |
| `DELETE /api/library/:id?cloud=1` | | `204`; `cloud=1` also deletes the uploaded copies. No confirmation dialog on the Mac: the web UI asks. Local files go to the Trash. Without `cloud=1` the cloud copies stay, even for a cloud-only item (it only leaves the library). If a cloud delete fails: `500 internal`, the item stays with `error` set. `409 busy` while a job runs. |
| `GET /api/agents` | | `Agents` |
| `POST /api/agents/:id/disconnect` | | `Agents`; ends that agent's session (its recording stops). `404` when it isn't connected. |
| `GET /api/transcription` | | `Transcription` |
| `GET /api/library/:id/transcript` | | `Transcript`; `404` when there's none. |
| `PUT /api/library/:id/transcript` | `{ segments: { id?: string, start, end, text, speaker }[] }` | `Transcript`, with `edited: true`. Replaces every segment (empty text drops one); times in raw seconds, `0 ≤ start < end`; a segment keeps its word timings only if its id, text and times are unchanged. Rewrites the `.vtt`/`.srt` files and the subtitles in the export. `409 busy` while a job runs. |
| `POST /api/library/:id/transcript` | `{ language?: string, tracks?: "both"\|"voice"\|"system" }` | `Recording` (job started, `transcript.status: "queued"`). Transcribes again from the raw capture; defaults come from Settings. `409 not_configured` before macOS 26 or without ffmpeg; `400` without the raw capture or without audio on the chosen tracks; `409 busy`. If it fails and there was a transcript, that one stays (`status: "done"`, with `error`). |
| `GET /api/library/:id/transcript.vtt?media=final\|raw&lang=` | | WebVTT for `<track>`. `media=final` (default when exported) maps the cues to the export's time, dropping cut parts; `raw` keeps the capture's time. Where people talk at once, one cue holds both lines (cues never overlap). `404` with no transcript; `409 not_configured` for `final` when the export's cut parts are unknown (an older export with silences cut: export again). |
| `GET /api/search?q=` | | `{ hits: { id: string, at: number, snippet: string }[] }`: recordings whose transcript has every word of `q` (case and accents ignored), with the raw time of the first match and the text around it. |
| `GET /media/:id/{final,raw}` | | the file; supports `Range` (206) so `<video>` can seek, and `If-Range`: when it doesn't match the current `ETag` (size and modification time in ms) or `Last-Modified`, the whole file is sent (200). One range per request (`bytes=a-b`, `a-`, `-n`); several ranges get the whole file (200); out of range is `416` with `Content-Range: bytes */<size>`. |
| `GET /media/:id/stream` | | `302` to a presigned S3 URL, or proxies Drive with `Range` |
| `GET /media/:id/thumb.jpg` | | JPEG (up to 640×400), made once and cached as `thumb.jpg` in the recording folder; made again when the video is newer (after a re-export) |
| `GET /media/:id/log` | | `text/plain` (`process.log`) |
| `GET /api/events` | | Server-Sent Events, below |

## Events (`GET /api/events`)

Each message is `event: <name>` and `data: <json>`. On connect the server first sends `hello`.

| Event | Data | When |
| --- | --- | --- |
| `hello` | `{ state: RecorderState, permissions: Permissions }` | on connect |
| `state` | `RecorderState` | phase, countdown, error or mic-warning changes, and once a second while recording (for `elapsed`) |
| `mic` | `{ level: number }` | up to 10 times a second while recording, or while a mic preview is open |
| `recording` | `Recording` | an item was added or changed (status, title, star, links, ...) |
| `progress` | `{ id: string, progress: number }` | while processing, uploading or downloading; at most 4 a second per item |
| `removed` | `{ id: string }` | an item left the library |
| `permissions` | `Permissions` | a permission changed (checked every 2 s while a client is connected) |
| `settings` | `Settings` | settings changed (from anywhere, including the menu bar) |
| `driveConnect` | `{ ok: boolean, message: string }` | Google sign-in (`POST /api/drive/connect`) finished or failed |
| `agents` | `Agents` | an agent connected or disconnected, was allowed or refused something, or started or stopped a recording |
| `navigate` | `{ path: string, nonce: string }` | "Open MacRec", "Settings…" or a Recent item was chosen while a page is open. Sent only to the idle page that connected last with a page id (pages connect with `?page=<id>` and report `PUT /api/pages/:id`). The page must answer with `POST /api/navigated` within 1.5 s; if it doesn't (a closed tab the server hasn't noticed yet), its stream is dropped and the app opens a new tab. An idle page shows `path` and puts `#macrec-<nonce>` in its address for 4 s, which the app uses to bring that same tab forward (AppleScript in Safari and Chromium browsers, after macOS asks once; off the main thread, 3 s timeout). A busy page sends `path` to `POST /api/open` instead, so a dialog or an unsaved trim is never replaced. |

Also a comment line (`: ping`) every 15 s to keep the connection open.

`GET /api/events?micPreview=1` also listens to the mic while that connection is open and sends
`mic` events, for the level meter in Settings › Audio and Welcome. Nothing is recorded.
