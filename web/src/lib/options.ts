// The choices in Settings and on a recording, in words (from the app's
// Store/Settings.swift).

import type { ExportProfile, Settings } from "@/lib/api"

export const profiles: {
  value: ExportProfile
  label: string
  description: string
}[] = [
  { value: "share", label: "Share", description: "1080p H.264, small" },
  { value: "web", label: "Web", description: "1440p H.264, fast start" },
  {
    value: "archive",
    label: "Archive",
    description: "native HEVC, high quality",
  },
]

export function profileLabel(p: ExportProfile) {
  const x = profiles.find((o) => o.value === p)!
  return `${x.label}: ${x.description}`
}

export const outputScales: { value: Settings["outputScale"]; label: string }[] =
  [
    { value: "native", label: "Native (full pixels)" },
    { value: "p2160", label: "At most 4K" },
    { value: "p1440", label: "At most 1440p" },
    { value: "p1080", label: "At most 1080p" },
  ]

export const codecs: { value: Settings["codec"]; label: string }[] = [
  { value: "hevc", label: "HEVC (smaller)" },
  { value: "h264", label: "H.264 (plays anywhere)" },
]

export const captureModes: { value: Settings["captureMode"]; label: string }[] =
  [
    { value: "display", label: "Whole display" },
    { value: "window", label: "One window" },
    { value: "region", label: "A region" },
  ]

export const afterUploads: {
  value: Settings["afterUpload"]
  label: string
  description: string
}[] = [
  {
    value: "keep",
    label: "Keep everything",
    description: "The raw capture and the export stay on this Mac.",
  },
  {
    value: "deleteRaw",
    label: "Delete the raw capture",
    description: "Keeps the exported video; you can't export it again.",
  },
  {
    value: "deleteLocal",
    label: "Delete the local copy",
    description: "Plays from the cloud; Download brings it back.",
  },
]
