import type { About, Permissions, Recording, Settings } from "@/lib/api"
import { welcomeSteps, type WelcomeStep } from "@/lib/router"

// The first-run steps, as the card flow (/welcome) and the checklist in
// Settings › About both show them.

export type SetupFacts = {
  permissions: Permissions | null
  about: About | undefined
  settings: Settings | null
  items: Recording[] | null
}

export const stepTitle: Record<WelcomeStep, string> = {
  screen: "Screen Recording",
  microphone: "Microphone",
  camera: "Camera",
  ffmpeg: "ffmpeg",
  shortcut: "Your shortcut",
  test: "A test recording",
}

// Steps you can leave undone without missing anything you need to record.
export const optionalSteps: ReadonlySet<WelcomeStep> = new Set([
  "camera",
  "shortcut",
  "test",
])

// stepDone: true when done, false when not, undefined while unknown.
export function stepDone(
  step: WelcomeStep,
  f: SetupFacts
): boolean | undefined {
  switch (step) {
    case "screen":
    case "microphone":
    case "camera":
      return f.permissions ? f.permissions[step] === "granted" : undefined
    case "ffmpeg":
      return f.about ? !!f.about.ffmpeg : undefined
    case "shortcut":
      return f.settings ? !!f.settings.shortcutRecord : undefined
    case "test":
      return f.items ? f.items.length > 0 : undefined
  }
}

// firstOpenStep: where /welcome opens: the first step left to do, or the
// first one when all are done. Undefined until the facts are in.
export function firstOpenStep(f: SetupFacts): WelcomeStep | undefined {
  const states = welcomeSteps.map((s) => stepDone(s, f))
  if (states.some((d) => d === undefined)) return undefined
  return welcomeSteps[states.indexOf(false)] ?? welcomeSteps[0]
}

export function stepHref(step: WelcomeStep) {
  return `/welcome/${step}`
}
