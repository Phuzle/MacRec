import type { RecorderState, Recording } from "@/lib/api"

export function rec(patch: Partial<Recording> = {}): Recording {
  const id = patch.id ?? "r1"
  return {
    id,
    createdAt: "2026-12-20T10:00:00.000Z",
    title: "Demo",
    duration: 125,
    status: "processed",
    progress: 0,
    error: null,
    note: null,
    starred: false,
    hasMic: true,
    hasSystem: true,
    hasFinal: true,
    hasRaw: true,
    cloudOnly: false,
    sizeBytes: 12_300_000,
    trim: null,
    links: {},
    shareLink: null,
    transcript: null,
    startedBy: null,
    media: {
      final: `/media/${id}/final`,
      raw: `/media/${id}/raw`,
      stream: null,
      thumb: `/media/${id}/thumb.jpg`,
      log: null,
      captions: null,
    },
    ...patch,
  }
}

export function recorder(patch: Partial<RecorderState> = {}): RecorderState {
  return {
    phase: "idle",
    countdown: null,
    elapsed: 0,
    elapsedText: "00:00",
    lastError: null,
    mic: { level: 0, warning: null },
    storage: null,
    liveExport: null,
    ...patch,
  }
}
