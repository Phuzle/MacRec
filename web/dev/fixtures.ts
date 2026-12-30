// The mock's starting data: one recording in every status, a failed one with
// a log, settings, sources and permissions.

import type {
  About,
  Agents,
  Permissions,
  Recording,
  Settings,
  Sources,
  Transcript,
  TranscriptInfo,
} from "../src/lib/api"

export const day = 86_400_000

function iso(msAgo: number, now: number) {
  return new Date(now - msAgo).toISOString()
}

export function media(
  id: string,
  has: {
    final?: boolean
    raw?: boolean
    stream?: boolean
    log?: boolean
    thumb?: boolean
    captions?: boolean
  }
): Recording["media"] {
  return {
    final: has.final ? `/media/${id}/final` : null,
    raw: has.raw ? `/media/${id}/raw` : null,
    stream: has.stream ? `/media/${id}/stream` : null,
    thumb: has.thumb === false ? null : `/media/${id}/thumb.jpg`,
    log: has.log ? `/media/${id}/log` : null,
    captions: has.captions ? `/api/library/${id}/transcript.vtt` : null,
  }
}

// A made-up walkthrough, spread over the recording's length.
const lines: [string, "you" | "others"][] = [
  ["Okay, so this is the new export flow.", "you"],
  ["First I'll open the library and pick a recording.", "you"],
  ["Can you show where the trim handles are?", "others"],
  ["Sure. You drag these two handles to cut the start and the end.", "you"],
  ["Then click Save and export again, and it runs in the background.", "you"],
  ["Does it keep the captions in sync after a trim?", "others"],
  ["Yes, the captions follow the export, cuts and all.", "you"],
  ["And that's it. The link is copied when the upload finishes.", "you"],
]

export function transcriptFor(duration: number, when: string): Transcript {
  const step = duration / lines.length
  return {
    engine: "apple",
    model: "SpeechTranscriber",
    languages: ["en-US"],
    createdAt: when,
    edited: false,
    exportKept: null,
    segments: lines.map(([text, speaker], i) => ({
      id: `s${i + 1}`,
      start: +(i * step + 0.4).toFixed(2),
      end: +(i * step + Math.min(step - 0.2, 4.5)).toFixed(2),
      text,
      speaker,
      language: "en-US",
      confidence: 0.9,
      words: [],
    })),
  }
}

export const transcriptDone = (count = lines.length): TranscriptInfo => ({
  status: "done",
  progress: 1,
  error: null,
  languages: ["en-US"],
  segmentCount: count,
  engine: "apple",
})

const base = (id: string, createdAt: string): Recording => ({
  id,
  createdAt,
  title: "",
  duration: 0,
  status: "recorded",
  progress: 0,
  error: null,
  note: null,
  starred: false,
  hasMic: true,
  hasSystem: true,
  hasFinal: false,
  hasRaw: true,
  cloudOnly: false,
  sizeBytes: 0,
  trim: null,
  links: {},
  shareLink: null,
  transcript: null,
  startedBy: null,
  media: media(id, { raw: true }),
})

export const ids = {
  processing: "7f3c2a10-0001-4000-8000-000000000001",
  uploading: "7f3c2a10-0002-4000-8000-000000000002",
  failed: "7f3c2a10-0003-4000-8000-000000000003",
  uploaded: "7f3c2a10-0004-4000-8000-000000000004",
  processed: "7f3c2a10-0005-4000-8000-000000000005",
  recorded: "7f3c2a10-0006-4000-8000-000000000006",
  downloading: "7f3c2a10-0007-4000-8000-000000000007",
  cloudOnly: "7f3c2a10-0008-4000-8000-000000000008",
  starred: "7f3c2a10-0009-4000-8000-000000000009",
}

const s3 = (id: string) => `https://cdn.example.com/macrec/${id.slice(-6)}.mp4`
const drive = (id: string) =>
  `https://drive.google.com/file/d/1${id.replace(/-/g, "").slice(0, 24)}/view`

// thumbOf picks one of the six generated thumbnails for an id: the
// fixtures each get their own, new recordings one by hash (FNV-1a).
const fixtureThumbs: Record<string, number> = {
  [ids.processing]: 1,
  [ids.uploading]: 2,
  [ids.failed]: 4,
  [ids.uploaded]: 3,
  [ids.processed]: 5,
  [ids.recorded]: 6,
  [ids.starred]: 2,
  [ids.cloudOnly]: 5,
}
export function thumbOf(id: string) {
  if (fixtureThumbs[id]) return fixtureThumbs[id]
  let h = 0x811c9dc5
  for (const c of id) h = Math.imul(h ^ c.charCodeAt(0), 0x01000193) >>> 0
  return (h % 6) + 1
}

export function recordings(now = Date.now()): Recording[] {
  const r = (
    id: string,
    ago: number,
    patch: Partial<Recording>
  ): Recording => ({ ...base(id, iso(ago, now)), ...patch })
  return [
    r(ids.processing, 6 * 60_000, {
      title: "Sprint demo: new export flow",
      duration: 412,
      status: "processing",
      progress: 0.42,
      sizeBytes: 1_480_000_000,
    }),
    r(ids.uploading, 52 * 60_000, {
      title: "Bug repro: trim handles snap back",
      startedBy: { app: "claude", client: "claude-code" },
      duration: 96,
      status: "uploading",
      progress: 0.7,
      hasFinal: true,
      sizeBytes: 38_200_000,
      media: media(ids.uploading, { final: true, raw: true }),
    }),
    r(ids.failed, 3 * 3600_000, {
      title: "Weekly sync with design",
      duration: 1847,
      status: "failed",
      error:
        "Processing failed: the audio cleanup produced invalid audio (ffmpeg: [aac] Input contains (near) NaN/+-Inf).",
      sizeBytes: 3_910_000_000,
      media: media(ids.failed, { raw: true, log: true }),
    }),
    r(ids.uploaded, day + 2 * 3600_000, {
      title: "Onboarding walkthrough for new hires",
      duration: 120,
      status: "uploaded",
      starred: true,
      hasFinal: true,
      sizeBytes: 212_000_000,
      note: "Echo cancellation removed speaker bleed from 3 passages.",
      links: { s3: s3(ids.uploaded), drive: drive(ids.uploaded) },
      shareLink: s3(ids.uploaded),
      trim: { start: 4.5, end: 112 },
      transcript: transcriptDone(),
      media: media(ids.uploaded, { final: true, raw: true, captions: true }),
    }),
    r(ids.processed, 2 * day, {
      title: "Release notes 0.2 voiceover",
      duration: 188,
      status: "processed",
      hasFinal: true,
      sizeBytes: 54_600_000,
      transcript: transcriptDone(),
      media: media(ids.processed, { final: true, raw: true, captions: true }),
    }),
    r(ids.recorded, 3 * day, {
      title: "Quick question about the API",
      duration: 47,
      status: "recorded",
      hasSystem: false,
      sizeBytes: 118_000_000,
    }),
    r(ids.downloading, 9 * day, {
      title: "Customer call: Acme rollout",
      duration: 2290,
      status: "downloading",
      progress: 0.18,
      cloudOnly: true,
      hasRaw: false,
      sizeBytes: 0,
      links: { drive: drive(ids.downloading) },
      shareLink: drive(ids.downloading),
      media: media(ids.downloading, { stream: true, thumb: false }),
    }),
    r(ids.cloudOnly, 21 * day, {
      title: "Conference talk rehearsal",
      duration: 1520,
      status: "uploaded",
      cloudOnly: true,
      hasRaw: false,
      sizeBytes: 0,
      links: { s3: s3(ids.cloudOnly) },
      shareLink: s3(ids.cloudOnly),
      // A cached thumbnail outlives the local files.
      media: media(ids.cloudOnly, { stream: true }),
    }),
    r(ids.starred, 40 * day, {
      title: "How the library sync works",
      duration: 302,
      status: "uploaded",
      starred: true,
      hasFinal: true,
      hasRaw: false,
      sizeBytes: 88_000_000,
      links: { s3: s3(ids.starred) },
      shareLink: s3(ids.starred),
      media: media(ids.starred, { final: true }),
    }),
  ]
}

export const failedLog = `ffmpeg version 7.1 Copyright (c) 2000-2024 the FFmpeg developers
  built with Apple clang version 16.0.0 (clang-1600.0.26.4)
Input #0, mov,mp4,m4a,3gp,3g2,mj2, from 'raw.mov':
  Duration: 00:30:47.21, start: 0.000000, bitrate: 16934 kb/s
  Stream #0:0[0x1](und): Audio: aac (LC) (mp4a / 0x6134706D), 48000 Hz, stereo, fltp, 128 kb/s (default)
  Stream #0:1[0x2](und): Audio: aac (LC) (mp4a / 0x6134706D), 48000 Hz, mono, fltp, 96 kb/s
  Stream #0:2[0x3](und): Audio: aac (LC) (mp4a / 0x6134706D), 48000 Hz, mono, fltp, 96 kb/s
  Stream #0:3[0x4](und): Video: hevc (Main) (hvc1 / 0x31637668), yuv420p(tv, bt709), 3024x1964, 16650 kb/s, 60 fps
Stream mapping:
  Stream #0:1 (aac) -> highpass:default
  Stream #0:3 -> #0:0 (copy)
  amix:default -> Stream #0:1 (aac)
Press [q] to stop, [?] for help
[Parsed_arnndn_3 @ 0x600001a3c000] model: /Applications/MacRec.app/Contents/Resources/sh.rnnn
Output #0, mp4, to 'final.partial.mp4':
  Stream #0:0: Video: hevc (Main) (hvc1 / 0x31637668), yuv420p(tv, bt709), 3024x1964, q=2-31, 16650 kb/s, 60 fps
  Stream #0:1: Audio: aac (LC) (mp4a / 0x6134706D), 48000 Hz, mono, fltp, 128 kb/s
frame=19811 fps=1203 q=-1.0 size=  681472KiB time=00:05:30.18 bitrate=16904.6kbits/s speed=20.1x
[aac @ 0x14c80a400] Input contains (near) NaN/+-Inf
[aost#0:1/aac @ 0x600002c0c000] Error submitting audio frame to the encoder
[aost#0:1/aac @ 0x600002c0c000] Error encoding a frame: Invalid argument
[aost#0:1/aac @ 0x600002c0c000] Task finished with error code: -22 (Invalid argument)
[aost#0:1/aac @ 0x600002c0c000] Terminating thread with return code -22 (Invalid argument)
[out#0/mp4 @ 0x600001c3c000] Nothing was written into output file, because at least one of its streams received no packets.
Conversion failed!
`

export function defaultSettings(): Settings {
  return {
    captureMode: "display",
    fps: 60,
    codec: "hevc",
    outputScale: "native",
    countdown: 3,
    showCursor: true,
    clickHighlight: true,
    cameraBubble: false,
    recordSystemAudio: true,
    recordMic: true,
    micDeviceId: null,
    liveCleanMic: false,
    echoCancel: true,
    cleanAudio: true,
    rnnoiseEnabled: false,
    rnnoiseModelPath: "",
    normalizeLoudness: true,
    trimSilence: false,
    hardwareEncode: false,
    liveExport: true,
    liveExportOnlyOnPower: false,
    mixToSingleTrack: true,
    autoZoom: false,
    zoomLevel: 1.8,
    zoomOnlyBursts: true,
    autoProcess: true,
    exportProfile: "share",
    uploadDrive: true,
    uploadS3: true,
    autoUpload: false,
    afterUpload: "keep",
    confirmDelete: true,
    copyLinkOnUpload: true,
    copyLinkFrom: "s3",
    s3Endpoint: "https://8f2c.r2.cloudflarestorage.com",
    s3Region: "auto",
    s3Bucket: "recordings",
    s3Prefix: "macrec/",
    s3AccessKey: "AKIAEXAMPLE7Q2M",
    s3PathStyle: false,
    s3PublicBase: "https://cdn.example.com",
    s3PresignHours: 24,
    driveClientId: "123456789012-abcdefg.apps.googleusercontent.com",
    driveFolderId: "",
    driveShareAnyone: true,
    shortcutRecord: "cmd+shift+r",
    shortcutPause: "cmd+shift+p",
    transcribe: true,
    transcribeLanguage: null,
    transcribeTracks: "both",
    liveCaptions: false,
    agentsEnabled: false,
    deleteRawAfterDays: null,
    launchAtLogin: true,
    notifyWhenDone: true,
    recordingsFolder: "/Users/you/Movies/MacRec",
    onboarded: true,
    secrets: { s3Secret: true, driveClientSecret: true, driveConnected: true },
  }
}

export function sources(): Sources {
  return {
    displays: [
      { id: 1, name: "Built-in Retina Display", width: 3024, height: 1964 },
      { id: 2, name: "Studio Display", width: 5120, height: 2880 },
    ],
    windows: [
      { id: 101, app: "Safari", title: "MacRec docs" },
      { id: 102, app: "Xcode", title: "MacRec — RecorderController.swift" },
      { id: 103, app: "Figma", title: "Library redesign" },
    ],
    mics: [
      {
        id: "BuiltInMicrophoneDevice",
        name: "MacBook Pro Microphone",
        isDefault: true,
      },
      {
        id: "AppleUSBAudioEngine:Shure:MV7",
        name: "Shure MV7",
        isDefault: false,
      },
    ],
    cameras: [{ id: "FaceTimeHD", name: "FaceTime HD Camera" }],
  }
}

export function permissions(): Permissions {
  return { screen: "granted", microphone: "granted", camera: "unknown" }
}

export function about(port: number): About {
  return {
    apiVersion: 1,
    version: "0.2.0",
    ffmpeg: { path: "/opt/homebrew/bin/ffmpeg", version: "7.1" },
    folders: {
      recordings: "/Users/you/Movies/MacRec",
      support: "/Users/you/Library/Application Support/MacRec",
    },
    port,
    docs: "https://docs.phuzle.com/macrec",
  }
}

// Settings › AI agents: one agent connected, and what agents did lately.
export function agents(enabled: boolean): Agents {
  const now = Date.now()
  const at = (minutes: number) => new Date(now - minutes * 60_000).toISOString()
  return {
    enabled,
    command:
      "claude mcp add --scope user macrec -- /Applications/MacRec.app/Contents/MacOS/MacRec --mcp",
    executable: "/Applications/MacRec.app/Contents/MacOS/MacRec",
    connected: enabled
      ? [
          {
            id: "5d0c4c1e-0000-4000-8000-00000000a001",
            app: "claude",
            detail: "signed by Anthropic PBC · in Terminal",
            signed: true,
            client: "claude-code",
            since: at(12),
            allowedUntilDisconnect: true,
            recording: false,
          },
        ]
      : [],
    activity: [
      {
        at: at(8),
        app: "claude",
        client: "claude-code",
        action: "stopped",
        outcome: "saved",
        detail: "01:36",
      },
      {
        at: at(10),
        app: "claude",
        client: "claude-code",
        action: "record",
        outcome: "allowed until it disconnects",
        detail: "One window: Safari “MacRec — Welcome”",
      },
      {
        at: at(12),
        app: "claude",
        client: "claude-code",
        action: "connected",
        outcome: "connected",
        detail: "signed by Anthropic PBC · in Terminal",
      },
      {
        at: at(90),
        app: "node",
        client: "demo-bot",
        action: "record",
        outcome: "denied",
        detail: "The whole screen of Built-in Retina Display",
      },
    ],
  }
}
