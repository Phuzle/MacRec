# MacRec local API (v1)

The contract between the app's built-in server (phase 2 of `docs/plans/overhaul.md`) and the web UI
in `web/` (phase 3). Both sides build to this file; change it here first, in the same pull request
as the code that needs the change. `GET /api/about` returns `apiVersion: 1`.

## Basics

- Server: Hummingbird 2 inside the app, `127.0.0.1` only. Default port `7341`; if taken, the next
  free one up to `7360`. The port in use is in `GET /api/about` and in the app's menu.
- Web assets: `MacRec.app/Contents/Resources/web` (the built `web/dist`). `MACREC_WEB_DIR=<path>`
  overrides it (for development).
- JSON everywhere, `camelCase` keys, dates as ISO 8601 strings in UTC, durations in seconds
  (number), sizes in bytes (number). Missing optional values are `null`, never left out.
- Errors: HTTP 4xx/5xx with `{ "error": { "code": string, "message": string, "fix": string | null } }`.
  `message` is plain words for the user; `fix` says what to do, if anything.
  Codes used: `unauthorized`, `forbidden_host`, `forbidden_origin`, `not_found`, `bad_request`,
  `busy` (a job is already running for that item), `permission_missing`, `not_configured`, `internal`.

## Access

1. "Open MacRec" in the menu makes a one-time token (32 random bytes, base64url, valid 60 s, single
   use) and opens `http://127.0.0.1:<port>/auth?t=<token>&next=/<path>`.
2. `GET /auth` checks the token, sets `macrec_session=<random 32 bytes>; HttpOnly; SameSite=Strict; Path=/`
   (no `Max-Age`: it lasts until the browser quits; the server also forgets sessions when the app
   quits), then `302` to `next` (only same-origin paths starting with `/`).
3. Every other route needs the cookie, or answers `401 unauthorized` (pages: a small HTML page
   saying "Open MacRec from the menu bar to sign in").
4. `Host` must be `127.0.0.1:<port>`, `localhost:<port>` or `macrec.localhost:<port>`, otherwise
   `403 forbidden_host`. `POST`/`PUT`/`PATCH`/`DELETE` need an `Origin` matching the `Host`,
   otherwise `403 forbidden_origin`. No CORS headers.
5. Development only (DEBUG builds, never release builds): `MACREC_DEV_ORIGIN=http://localhost:5173`
   also allows that origin, so the Vite dev server can proxy to a running app.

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
  media: {
    final: string | null;      // "/media/<id>/final" when hasFinal
    raw: string | null;        // "/media/<id>/raw" when hasRaw
    stream: string | null;     // "/media/<id>/stream" when cloudOnly and streamable
    thumb: string | null;      // "/media/<id>/thumb.jpg", null when no local file
    log: string | null;        // "/media/<id>/log" when process.log exists
  };
}

type RecorderPhase = "idle" | "countdown" | "recording" | "paused" | "finishing";
interface RecorderState {
  phase: RecorderPhase;
  countdown: number | null;    // seconds left while phase == "countdown"
  elapsed: number;
  elapsedText: string;         // "04:07" or "1:04:07", same text as the menu bar and HUD
  lastError: string | null;
  mic: { level: number; warning: string | null };   // level 0...1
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
  // Shortcuts ("cmd+shift+r" style; keys: cmd, shift, opt, ctrl, then one key)
  shortcutRecord: string;
  shortcutPause: string;
  // App
  launchAtLogin: boolean;
  notifyWhenDone: boolean;
  recordingsFolder: string;      // absolute path
  onboarded: boolean;
  // Read-only: present in GET, ignored in PATCH
  secrets: { s3Secret: boolean; driveClientSecret: boolean; driveConnected: boolean };
}

interface Storage {
  local: { usedBytes: number; freeBytes: number; count: number };
  drive: { usedBytes: number; limitBytes: number | null; appBytes: number; appCount: number } | null; // null when off
  s3: { usedBytes: number; count: number } | null;
  errors: Partial<Record<Destination, string>>;
}

interface About {
  apiVersion: 1;
  version: string;               // CFBundleShortVersionString
  ffmpeg: { path: string; version: string } | null;
  folders: { recordings: string; support: string };
  port: number;
  docs: "https://docs.phuzle.com/macrec";
}
```

## Routes

| Method and path | Body | Answer |
| --- | --- | --- |
| `GET /api/about` | | `About` |
| `GET /api/state` | | `RecorderState` |
| `POST /api/record/start` | `{ mode?: "display"\|"window"\|"region", displayId?: number, windowId?: number }` | `RecorderState`. `region` always opens the native region picker. |
| `POST /api/record/{stop,pause,resume,cancel}` | | `RecorderState` (`cancel` = cancel the countdown) |
| `GET /api/sources` | | `Sources` |
| `GET /api/permissions` | | `Permissions` |
| `POST /api/permissions/{screen,microphone,camera}/request` | | `{ permissions: Permissions, openedSystemSettings: boolean }` |
| `GET /api/settings` | | `Settings` |
| `PATCH /api/settings` | any subset of `Settings` | `Settings`; unknown keys or bad values → `400 bad_request` naming the key |
| `PUT /api/secrets/s3` | `{ secret: string }` (`""` clears it) | `{ s3Secret: boolean }` |
| `PUT /api/secrets/drive` | `{ clientSecret: string }` | `{ driveClientSecret: boolean }` |
| `POST /api/drive/connect` | | `{ started: true }`; opens Google sign-in in the browser; `settings` event when done |
| `POST /api/drive/disconnect` | | `Settings` |
| `POST /api/test/{s3,drive}` | | `{ ok: boolean, message: string }` |
| `GET /api/storage` | | `Storage` |
| `GET /api/library` | | `{ items: Recording[] }`, newest first |
| `GET /api/library/:id` | | `Recording` |
| `PATCH /api/library/:id` | `{ title?: string, starred?: boolean, trim?: { start, end } \| null }` | `Recording` |
| `POST /api/library/:id/process` | `{ skipRnnoise?: boolean, profile?: "share"\|"web"\|"archive" }` | `Recording` (job started) |
| `POST /api/library/:id/upload` | `{ destinations?: Destination[] }` | `Recording` |
| `POST /api/library/:id/{download,cancel,reveal,copy-link}` | | `Recording` |
| `DELETE /api/library/:id?cloud=1` | | `204`; `cloud=1` also deletes the uploaded copies. No confirmation dialog on the Mac: the web UI asks. |
| `GET /media/:id/{final,raw}` | | the file; supports `Range` (206) so `<video>` can seek |
| `GET /media/:id/stream` | | `302` to a presigned S3 URL, or proxies Drive with `Range` |
| `GET /media/:id/thumb.jpg` | | JPEG, made once and cached in the recording folder |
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

Also a comment line (`: ping`) every 15 s to keep the connection open.

`GET /api/events?micPreview=1` also listens to the mic while that connection is open and sends
`mic` events, for the level meter in Settings › Audio and Welcome. Nothing is recorded.
