# MacRec 0.2 plan: fixes, web UI, new menu bar, docs

Written 2026-12-27 on the release Mac, after the first real recording with 0.1.0. All the work here
happens on the development Mac; the release Mac only builds releases (`scripts/release.sh`).
Phases are in order, and each one ends in something you can release.

## What went wrong with 0.1.0

| # | Problem | Cause (checked) |
| - | --- | --- |
| 1 | The first recording's processing failed with `[aac] Input contains (near) NaN/+-Inf` | **ffmpeg's `arnndn` filter with the bundled `sh.rnnn` model.** Without `arnndn` the same graph passes. It still fails in mono, on the first 100 s only, and with one filter thread. With `-vn` it passes, so it depends on how ffmpeg cuts the audio into frames. That makes it intermittent, not safe. 0.1.0 is the first release to use the bundled model by default (`Processor.swift`, `audioGraph`). |
| 2 | Timer in the menu bar changes width every second | `MenuBarExtra` labels drop most SwiftUI modifiers, `.monospacedDigit()` included, so the status item uses the proportional menu-bar font. |
| 3 | Timer in the floating HUD changes width | `HUDView` (`UI/Overlays.swift:119`) uses SF Mono, but the text has no fixed frame inside an `HStack` with a `Spacer` and a mic meter that appears and disappears. Check on the dev Mac. The fix below covers both. |
| 4 | Menu stays open after Settings, Library or Start recording | `.menuBarExtraStyle(.window)` never closes itself when a button runs an action. |
| 5 | The UI looks poor (3/10, next to tuck at 5 and ferrybox at 7) | Stock SwiftUI forms and lists, no design system. |

Other things seen in that recording:
- The system-audio track (`raw.mov` track 0) is pure digital silence (`-inf` dB). Either nothing was playing, or system-audio capture is broken. Check by playing audio while recording.
- `raw.mov` has three audio tracks: system, mic, and the live-cleaned mic. Processing ignores the third. Decide whether processing should use it, or stop writing it.
- After a failure, a partial `final.mp4` (45 MB) stays next to `raw.mov`. Write to `final.partial.mp4` and rename it on success.
- The library only shows the last 600 characters of stderr. Keep the whole ffmpeg log as `process.log` in the recording folder, and link to it from the error.

## Phase 0: hotfix (0.1.1)

Small changes; ship them before the big work.

1. **RNNoise off by default.** Use `arnndn` only when Settings has a model path, as before 0.1.0. Keep `sh.rnnn` in the bundle, but behind an "RNNoise (experimental)" switch that defaults to off. If ffmpeg fails and its log contains `NaN`, run again without `arnndn` once, and add a note to the recording ("RNNoise skipped: it produced invalid audio"). Test: process `~/Movies/MacRec/2026-12-27_121142` (copy it to the dev Mac) with the switch on and off. Off must pass; on must pass through the fallback.
   - Later, try an alternative to `arnndn`: Apple voice processing (`AVAudioEngine` input with `setVoiceProcessingEnabled(true)`) for the live mic, or RNNoise linked in-process with output checked for NaN. Keep `afftdn` as the default denoiser until then.
2. **Timers that don't move.** One formatter (`elapsedText`) feeding:
   - the menu bar: `NSStatusItem.button.attributedTitle` using `NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)`. This lands with the menu-bar rewrite in phase 1; for 0.1.1 drop the time from the label and show only the red dot.
   - the HUD: `.font(.system(.title3).monospacedDigit().weight(.medium))`, plus `.frame(width: <width of "00:00:00">, alignment: .leading)`. Measure that width once with `NSAttributedString.size()`.
3. **Write to a partial file, keep the whole log** (see above).

## Phase 1: native menu bar and HUD (0.2.0-alpha)

Only these stay native: the menu bar, the HUD, the region picker, the countdown and the camera bubble. They float over other apps and must stay out of the recording.

**Menu bar: `NSStatusItem` + `NSMenu` instead of `MenuBarExtra`.** A real menu closes when you choose an item, works from the keyboard, and looks native. That fixes problem 4 without workarounds.

```
● Record Display            ⌘⇧R      (while recording: ■ Stop  12:34 ⌘⇧R)
  Record Window           ▸ [window list]
  Record Region…                        (while recording: ❚❚ Pause ⌘⇧P)
  ─────────────
  Display: Built-in Retina ▸
  Microphone: MacBook Mic  ▸ [devices, Off]
  ✓ System audio
  ✓ Camera bubble
  ─────────────
  Recent                   ▸ [last 5: title · 1:47 · status; click = copy link or reveal]
  Open MacRec              ⌘O           (web UI: library)
  Settings…                ⌘,           (web UI: settings)
  ─────────────
  Quit MacRec              ⌘Q
```

- Status item: the `record.circle` template image when idle; while recording, a red dot plus the timer in tabular digits (phase 0, item 2); a progress ring while processing.
- Starting a recording from the menu closes it at once, then shows the countdown on screen.
- Errors such as a missing permission show in the menu as a disabled item with a "Fix…" item below it, which opens the right page of System Settings.

**HUD redesign.** A 220×44 capsule with a dark material: red dot, fixed-width timer, mic meter (always laid out, dimmed when the mic is off), pause and stop. You can drag it; it remembers where it was, keeps out of the menu bar's way, and is excluded from capture (it is today: keep that).

Done when the menu closes after every item, neither timer moves for 10 minutes, and keyboard-only use works (⌘⇧R, arrow keys in the menu).

## Phase 2: local web server and API

MacRec serves its own web UI, the way ferrybox does (`127.0.0.1:7319`, React).

- **Server:** [Hummingbird 2](https://github.com/hummingbird-project/hummingbird) (SwiftNIO, async/await) as an SPM dependency, inside the app process. Listen on `127.0.0.1` only, on a fixed default port (suggestion: `7341`, configurable, next free one if taken). Web assets are built into `MacRec.app/Contents/Resources/web` and served from there.
- **Address:** `http://127.0.0.1:7341`. "Open MacRec" opens it in the default browser. For a readable address, alm can map `macrec.localhost` to it; don't depend on that.
- **Access** (ferrybox needs a password because it is a daemon; MacRec can hand the browser a token instead):
  - On "Open MacRec", the app makes a one-time token and opens `/auth?t=<token>`. The server exchanges it for a random session cookie (`HttpOnly`, `SameSite=Strict`), then redirects to `/`.
  - Refuse requests without the cookie, requests whose `Host` isn't `127.0.0.1:<port>`, `localhost:<port>` or `macrec.localhost:<port>` (DNS rebinding), and changes whose `Origin` doesn't match (CSRF).
  - Secrets (S3 secret key, Drive refresh token) stay in the Keychain. The API only accepts them, never returns them: it reports "set" or "not set".
- **API** (JSON; live updates by Server-Sent Events):
  - `GET /api/events`: state changes (recording, countdown, elapsed time each second, progress, library changes, permission changes).
  - `GET /api/state`, `POST /api/record/{start,stop,pause,resume,cancel}`, `GET /api/sources` (displays, windows, mics, cameras).
  - `GET/PATCH /api/settings`, `PUT /api/secrets/{s3,drive}`, `POST /api/drive/connect` (opens the OAuth flow).
  - `GET /api/library`, `GET /api/library/:id`, `PATCH /api/library/:id` (title, star, trim), `POST /api/library/:id/{process,upload,download,cancel,reveal}`, `DELETE /api/library/:id?cloud=1`.
  - `GET /media/:id/{final,raw}` with HTTP range requests, so `<video>` can seek; `GET /media/:id/thumb.jpg` (made once with `AVAssetImageGenerator` and cached); `GET /media/:id/log`.
  - `GET /api/permissions`, `POST /api/permissions/:kind/request`, `GET /api/about` (version, ffmpeg path and version, folders).
- Move the logic out of the SwiftUI views and into `Store/`, `Pipeline` and `RecorderController`. The API and the menu bar both call those.

## Phase 3: web UI

Use **ferrybox's stack and look**, so the apps feel related and the parts can be copied: Vite 8 + React 19 + TypeScript + Tailwind 4 + shadcn/ui (Radix) + Geist + lucide-react + sonner, light and dark, in `web/`, with a `bun dev/mock.ts` mock API like ferrybox's `web/dev`. Copy ferrybox's `web/components.json`, theme tokens and sidebar layout rather than designing from scratch.

Pages:
- **Library** (home): a grid of cards (thumbnail, title, duration, date, status chip, progress bar while busy). Filters: All, Starred, Uploaded, Failed. Search. On hover: copy link, reveal in Finder, re-export, upload, delete. Shows how much space recordings use (today's `StorageBar`).
- **Recording**: player, title editing, trim (two handles on a scrubber with filmstrip thumbnails; replaces `TrimSheet`), export profile, upload destinations with each link, notes such as the echo-cancellation result. For a failure: the error in plain words, "Retry", "Retry without RNNoise", and "Show log".
- **Settings**, as sections in a sidebar:
  - Recording: default mode, fps, codec, scale, countdown, cursor, click highlight, camera.
  - Audio: system audio, microphone and device, live clean, echo cancellation, cleanup, RNNoise (experimental), loudness, silence trim.
  - Auto-zoom: on/off, level, bursts only.
  - Export: the default profile.
  - Uploads: S3 and Google Drive, a "Test" button for each, after-upload choice, copy link.
  - Shortcuts.
  - Storage: folder, cleanup.
  - About: version, ffmpeg, permissions with "Fix" buttons, logs, a docs link.
- **Welcome** (first run, replaces `Onboarding`): permission steps that update live over SSE, ffmpeg check, shortcut, a test recording.
- The page title shows the recording state; a slim bar at the top shows the live timer and stop while recording.

Then delete the SwiftUI windows (`LibraryView`, `SettingsView`, `GeneralSettings`, `Onboarding`, `RecordingRow`, `TrimSheet`, `StorageBar`, `LibraryFilter`, `MicPreview`). `MicPreview` becomes a level meter in Settings › Audio fed by SSE.

**Build and CI:** `scripts/build.sh` runs `bun install --frozen-lockfile && bun run build` in `web/` and copies `web/dist` into the app. Bun is needed on the release Mac too; `release.sh` should check for it. **Linux CI on pull requests:** typecheck, lint, unit tests and a build of `web/`, plus `swift build` on Linux if the server code can be split into a target that builds there (optional). That fits the rule: PRs gate on Linux, macOS is tested locally.

Done when everything that today's windows do works from the browser, the menu bar and HUD work, the SwiftUI windows are gone, and `bun run build` and the tests pass in CI.

## Phase 4: docs on docs.phuzle.com/macrec, with screenshots

Same setup as ferrybox: the docs live in this repo under `docs/site` and are published to `Phuzle/docs` → `content/docs/macrec/` by that repo's reusable workflow.

1. **Pages** (`.md`, with `title` and `description` frontmatter, following the rules in Phuzle/docs README): `index`, `install` (brew cask, permissions, ffmpeg), `quick-start`, `recording` (modes, shortcuts, HUD, camera), `library`, `processing` (cleanup, echo cancellation, auto-zoom, loudness, RNNoise), `uploads/s3`, `uploads/google-drive`, `settings`, `troubleshooting` (processing failures, permissions after updates, unsigned builds), `building` (from source, signing certificate, release). Add `meta.json`, `app.json` (`"name": "MacRec"`, `"status": "in-development"`, `"github": "https://github.com/Phuzle/MacRec"`, a licence once there is one), and `icon.png`.
2. **Screenshots:**
   - Web UI: Playwright against the mock API (`bun run screenshots`), light and dark, written to `docs/site/images/`. They can be regenerated on Linux in CI, so they never go stale.
   - Native parts (menu, HUD, region picker): `screencapture -o -l <windowid>` on the dev Mac. Name them for their page, such as `images/menu.png` and `images/hud.png`, 2x, under 3 MB each.
3. **Publishing** (each step needs Shivam's yes):
   1. A PR to Phuzle/docs adding `"macrec": { "repo": "Phuzle/MacRec" }` to `content/sources.json`.
   2. A deploy key with write access on Phuzle/docs; its private half saved as `DOCS_DEPLOY_KEY` in Phuzle/MacRec.
   3. `.github/workflows/docs.yml` in MacRec, a copy of ferrybox's, with `slug: macrec`, `path: docs/site`, and `uses: Phuzle/docs/.github/workflows/publish.yml@<full SHA>` (main is at `db0048d86f467cae54bfe364fe124349e5d11226` today). It runs on Linux, so it doesn't wait for macOS runners.
   4. A `check-only: true` job in the PR workflow, so broken docs fail the PR.
   5. `release.sh --publish` ends with `gh workflow run docs.yml -R Phuzle/MacRec -f version=$v`. Releases still build on the release Mac; docs publish from CI, the same way the cask goes to the tap.
4. Point people at the docs: set the repo's homepage to `https://docs.phuzle.com/macrec`, use it as the cask's `homepage` in `scripts/update-cask.sh`, and link it from the tap README and the app's About page.

## Also

- Add a LICENSE (alm is MIT, ferrybox AGPL-3.0) before docs go live; `app.json` shows it.
- Fix the Swift 6 concurrency warnings while moving the logic out of the views.
- UX pass once phase 3 lands: every action gives feedback within 100 ms, nothing leaves a window open behind it, Esc closes dialogs, every error says how to fix it.

## Release order

0.1.1 (phase 0) → 0.2.0 (phases 1–3, the new UI) → docs go live with 0.2.0. Each release: merge to main on GitHub, pull on the release Mac, then `GH_TOKEN=$(gh auth token -u shivamdevs) scripts/release.sh vX.Y.Z --publish`.
