import * as React from "react"
import {
  ArrowLeftIcon,
  ArrowRightIcon,
  CheckIcon,
  CircleIcon,
  RefreshCwIcon,
  SquareIcon,
  type LucideIcon,
  FilmIcon,
  KeyboardIcon,
  VideoIcon,
} from "lucide-react"
import { AnimatePresence, motion, type Variants } from "motion/react"
import { toast } from "sonner"

import { BrandMark } from "@/components/brand-mark"
import { MicMeter } from "@/components/mic-meter"
import {
  FixButton,
  PermissionState,
  permissionText,
} from "@/components/permission-row"
import { ShortcutInput } from "@/components/shortcut-input"
import { Button } from "@/components/ui/button"
import { Skeleton } from "@/components/ui/skeleton"
import { api, type About, type Permissions, type Settings } from "@/lib/api"
import { useBusy } from "@/lib/busy"
import { run } from "@/lib/actions"
import { prefersReducedMotion, tokens } from "@/lib/motion"
import { Link, navigate, welcomeSteps, type WelcomeStep } from "@/lib/router"
import {
  firstOpenStep,
  optionalSteps,
  stepDone,
  stepHref,
  stepTitle,
  type SetupFacts,
} from "@/lib/setup-steps"
import { useFetch } from "@/lib/use-fetch"
import { useLive, useMicPreview } from "@/lib/use-live"
import { useSettings } from "@/lib/use-settings"
import { cn } from "@/lib/utils"

const testSeconds = 5
// How long "start" may take to show a countdown or a recording.
const startTimeoutMs = 10_000
// How long a step shows its tick before the next one comes by itself.
export const advanceDelayMs = 900
// How long the finish stays after it has drawn, before the library.
const finishHoldMs = 500

// WelcomePage is the first run (replaces the Mac's Onboarding): one step per
// card, /welcome/<step>. Each step updates by itself as permissions change
// (SSE), and moves on by itself when it becomes done while you look at it:
// a permission allowed, ffmpeg found, the test recorded. /welcome opens the
// first step left to do.
export function WelcomePage({ step }: { step?: WelcomeStep }) {
  const { permissions, items } = useLive()
  const { settings, patch } = useSettings()
  const about = useFetch(() => api.about())
  const test = useTestRecording()
  const facts: SetupFacts = { permissions, about: about.data, settings, items }
  const t = tokens()

  // /welcome: open the first step left to do.
  const open = firstOpenStep(facts)
  React.useEffect(() => {
    if (!step && open) navigate(stepHref(open), { replace: true })
  }, [step, open])

  const index = step ? welcomeSteps.indexOf(step) : -1
  const last = index === welcomeSteps.length - 1
  const [dir, setDir] = React.useState(1)
  const [finishing, setFinishing] = React.useState(false)

  const finish = (animate: boolean) => {
    void patch({ onboarded: true })
    if (animate) setFinishing(true)
    else navigate("/")
  }
  const go = (to: number) => {
    if (to >= welcomeSteps.length) return finish(true)
    if (to < 0 || to === index) return
    setDir(to > index ? 1 : -1)
    navigate(stepHref(welcomeSteps[to]), { replace: true })
  }

  // Moving on by itself: only when the step becomes done while it shows (a
  // known "not yet" turning into "done"), never when you come back to a step
  // that is done already.
  const done = step ? stepDone(step, facts) : undefined
  const signal = step === "test" ? !!test.rec : done
  const [seen, setSeen] = React.useState({ step, signal })
  const [advance, setAdvance] = React.useState<WelcomeStep | null>(null)
  if (seen.step !== step || seen.signal !== signal) {
    if (seen.step === step && seen.signal === false && signal === true)
      setAdvance(step!)
    setSeen({ step, signal })
  }
  const next = React.useEffectEvent(() => go(index + 1))
  React.useEffect(() => {
    if (!advance || advance !== step) return
    const timer = setTimeout(next, advanceDelayMs)
    return () => clearTimeout(timer)
  }, [advance, step])

  React.useEffect(() => {
    if (!finishing) return
    const ms = prefersReducedMotion()
      ? finishHoldMs
      : t.finish * 1000 + finishHoldMs
    const timer = setTimeout(() => navigate("/"), ms)
    return () => clearTimeout(timer)
  }, [finishing, t.finish])

  const slide: Variants = {
    enter: (d: number) => ({ opacity: 0, x: 24 * d }),
    center: {
      opacity: 1,
      x: 0,
      transition: { duration: t.base, ease: t.easeOut },
    },
    exit: (d: number) => ({
      opacity: 0,
      x: -24 * d,
      transition: { duration: t.exit, ease: t.easeIn },
    }),
  }

  return (
    <div className="mx-auto flex w-full max-w-xl flex-col items-center gap-6 pt-2 text-center">
      <header className="flex flex-col items-center gap-3">
        {/* The finish draws its own mark: this one steps back. */}
        <BrandMark
          className={cn(
            "size-11 transition-opacity duration-(--motion-fast)",
            finishing && "opacity-0"
          )}
        />
        <div>
          <h1 className="text-2xl font-semibold tracking-tight">
            Welcome to MacRec
          </h1>
          <p className="mt-1 text-muted-foreground">
            Record your screen, your voice and your calls. A few things first.
          </p>
        </div>
      </header>

      <AnimatePresence mode="wait" initial={false}>
        {finishing ? (
          <Finish key="finish" />
        ) : (
          <motion.section
            key="steps"
            aria-label="Setup steps"
            className="w-full rounded-2xl p-6 text-left glass"
            exit={{
              opacity: 0,
              scale: 0.97,
              transition: { duration: t.exit, ease: t.easeIn },
            }}
          >
            <div className="min-h-[13rem]">
              {!step ? (
                <div className="flex flex-col gap-3">
                  <Skeleton className="h-6 w-48" />
                  <Skeleton className="h-4 w-full" />
                  <Skeleton className="h-9 w-28" />
                </div>
              ) : (
                <AnimatePresence mode="wait" custom={dir} initial={false}>
                  <motion.div
                    key={step}
                    custom={dir}
                    variants={slide}
                    initial="enter"
                    animate="center"
                    exit="exit"
                  >
                    <StepCard
                      step={step}
                      n={index + 1}
                      done={done === true}
                      facts={facts}
                      recheckFfmpeg={about.reload}
                      patch={patch}
                      test={test}
                    />
                  </motion.div>
                </AnimatePresence>
              )}
            </div>
            <footer className="mt-6 flex items-center gap-2 border-t pt-4">
              <Button
                variant="ghost"
                onClick={() => go(index - 1)}
                disabled={index <= 0}
              >
                <ArrowLeftIcon />
                Back
              </Button>
              <Dots
                current={index}
                done={(s) => stepDone(s, facts) === true}
                onPick={go}
              />
              {done || (step === "test" && test.rec) ? (
                <Button onClick={() => go(index + 1)} disabled={!step}>
                  {last ? "Finish" : "Next"}
                  {!last && <ArrowRightIcon />}
                </Button>
              ) : (
                <Button
                  variant="outline"
                  onClick={() => go(index + 1)}
                  disabled={!step}
                >
                  {last ? "Skip and finish" : "Skip"}
                </Button>
              )}
            </footer>
          </motion.section>
        )}
      </AnimatePresence>

      {!finishing && (
        <p className="text-sm text-muted-foreground">
          MacRec lives in your menu bar. These steps stay in Settings › About.{" "}
          <button
            type="button"
            onClick={() => finish(false)}
            className="underline underline-offset-4 hover:text-foreground"
          >
            Set up later
          </button>
        </p>
      )}
    </div>
  )
}

// Dots: one per step. A filled dot is done; the ring marks the step on
// screen and slides to the next one (a transform: the dots are 1.5 rem
// apart, so nothing is measured).
function Dots({
  current,
  done,
  onPick,
}: {
  current: number
  done: (s: WelcomeStep) => boolean
  onPick: (i: number) => void
}) {
  return (
    <div className="flex flex-1 justify-center">
      <ol aria-label="Steps" className="relative flex items-center">
        {current >= 0 && (
          <span
            aria-hidden
            className="pointer-events-none absolute top-0.5 left-0.5 size-5 rounded-full ring-2 ring-primary/70 transition-transform duration-(--motion-base) ease-out"
            style={{ transform: `translateX(${current * 1.5}rem)` }}
          />
        )}
        {welcomeSteps.map((s, i) => {
          const on = i === current
          const ok = done(s)
          return (
            <li key={s}>
              <button
                type="button"
                onClick={() => onPick(i)}
                aria-label={`${i + 1}. ${stepTitle[s]}${ok ? ": done" : ""}`}
                aria-current={on ? "step" : undefined}
                className="grid size-6 place-items-center rounded-full outline-none focus-visible:ring-2 focus-visible:ring-ring"
              >
                <span
                  aria-hidden
                  className={cn(
                    "size-2 rounded-full transition-colors duration-(--motion-fast)",
                    ok
                      ? "bg-primary"
                      : on
                        ? "bg-foreground/60"
                        : "bg-foreground/20"
                  )}
                />
              </button>
            </li>
          )
        })}
      </ol>
    </div>
  )
}

const stepIcon: Record<WelcomeStep, LucideIcon> = {
  screen: permissionText.screen.icon as LucideIcon,
  microphone: permissionText.microphone.icon as LucideIcon,
  camera: permissionText.camera.icon as LucideIcon,
  ffmpeg: FilmIcon,
  shortcut: KeyboardIcon,
  test: VideoIcon,
}

// StepCard: one step: what it is for, its state and what to do.
function StepCard({
  step,
  n,
  done,
  facts,
  recheckFfmpeg,
  patch,
  test,
}: {
  step: WelcomeStep
  n: number
  done: boolean
  facts: SetupFacts
  recheckFfmpeg: () => void
  patch: (p: Partial<Settings>, o?: { success?: string }) => unknown
  test: TestRecording
}) {
  const Icon = stepIcon[step]
  const t = tokens()
  return (
    <div
      className="flex flex-col gap-4"
      aria-label={`${stepTitle[step]}${done ? ": done" : ""}`}
    >
      <div className="flex items-center gap-3">
        <span className="grid size-10 shrink-0 place-items-center rounded-xl bg-primary/12 text-primary-text">
          <Icon className="size-5" aria-hidden />
        </span>
        <div className="min-w-0 flex-1">
          <p className="text-xs text-muted-foreground tabular-nums">
            Step {n} of {welcomeSteps.length}
            {optionalSteps.has(step) && " · optional"}
          </p>
          <h2 className="text-lg font-semibold tracking-tight">
            {stepTitle[step]}
          </h2>
        </div>
        <AnimatePresence initial={false}>
          {done && (
            <motion.span
              key="tick"
              className="grid size-7 place-items-center rounded-full bg-ok text-white"
              initial={{ opacity: 0, scale: 0.5 }}
              animate={{ opacity: 1, scale: 1 }}
              exit={{
                opacity: 0,
                transition: { duration: t.exit, ease: t.easeIn },
              }}
              transition={{ duration: t.base, ease: t.easeSpring }}
              aria-hidden
            >
              <CheckIcon className="size-4" strokeWidth={3} />
            </motion.span>
          )}
        </AnimatePresence>
      </div>
      {step === "screen" || step === "microphone" || step === "camera" ? (
        <PermissionStep kind={step} permissions={facts.permissions} />
      ) : step === "ffmpeg" ? (
        <FfmpegStep about={facts.about} recheck={recheckFfmpeg} />
      ) : step === "shortcut" ? (
        <>
          <p className="text-muted-foreground">
            Starts and stops recording from any app. Click it to choose other
            keys.
          </p>
          {facts.settings && (
            <ShortcutInput
              align="start"
              label="Start or stop recording"
              value={facts.settings.shortcutRecord}
              onChange={(v) =>
                patch({ shortcutRecord: v }, { success: "Shortcut changed" })
              }
            />
          )}
        </>
      ) : (
        <TestStep test={test} permissions={facts.permissions} />
      )}
    </div>
  )
}

function PermissionStep({
  kind,
  permissions,
}: {
  kind: "screen" | "microphone" | "camera"
  permissions: Permissions | null
}) {
  const value = permissions?.[kind]
  const micOn = kind === "microphone" && value === "granted"
  const level = useMicPreview(micOn)
  return (
    <>
      <p className="text-muted-foreground">{permissionText[kind].why}</p>
      <div className="flex flex-wrap items-center gap-3">
        <PermissionState value={value} />
        <FixButton kind={kind} value={value} size="default" />
      </div>
      {kind === "screen" && value !== "granted" && (
        <p className="text-xs text-muted-foreground">
          Already on in System Settings? macOS applies it after MacRec quits and
          opens again.
        </p>
      )}
      {micOn && (
        <div className="flex items-center gap-3">
          <MicMeter level={level} bars={24} />
          <span className="text-xs text-muted-foreground">
            Say something: the bars move.
          </span>
        </div>
      )}
    </>
  )
}

function FfmpegStep({
  about,
  recheck,
}: {
  about: About | undefined
  recheck: () => void
}) {
  if (!about)
    return <p className="text-muted-foreground">Looking for ffmpeg…</p>
  if (about.ffmpeg)
    return (
      <p className="text-muted-foreground">
        Found {about.ffmpeg.version} at{" "}
        <code className="font-mono text-xs">{about.ffmpeg.path}</code>. MacRec
        uses it to export.
      </p>
    )
  return (
    <>
      <p className="text-muted-foreground">
        MacRec needs ffmpeg to export recordings. Install it in Terminal:
      </p>
      <pre className="w-fit rounded-lg bg-muted px-3 py-2 font-mono text-xs">
        brew install ffmpeg
      </pre>
      <Button variant="outline" className="w-fit" onClick={recheck}>
        <RefreshCwIcon />
        Check again
      </Button>
    </>
  )
}

function TestStep({
  test,
  permissions,
}: {
  test: TestRecording
  permissions: Permissions | null
}) {
  const { recorder, phase, testing, rec: testRec, start } = test
  const required =
    permissions?.screen === "granted" && permissions?.microphone === "granted"
  return (
    <>
      <p className="text-muted-foreground">
        Records {testSeconds} seconds of your screen, then stops by itself and
        exports it.
      </p>
      <div className="flex flex-wrap items-center gap-3">
        {testing ? (
          <>
            <span className="inline-flex items-center gap-2 font-medium tabular-nums">
              <span className="rec-dot size-2.5 rounded-full bg-rec" />
              {phase === "countdown"
                ? `Starting in ${recorder?.countdown ?? 0}…`
                : phase === "finishing"
                  ? "Saving…"
                  : `Recording ${recorder?.elapsedText}`}
            </span>
            <Button
              variant="outline"
              onClick={() =>
                (phase === "countdown" ? api.cancel() : api.stop()).catch(
                  () => {}
                )
              }
            >
              <SquareIcon className="fill-current" />
              {phase === "countdown" ? "Cancel" : "Stop"}
            </Button>
          </>
        ) : (
          <Button
            onClick={start}
            disabled={!required || phase !== "idle"}
            variant={testRec ? "outline" : "default"}
          >
            <CircleIcon
              className={cn("fill-rec text-rec", !required && "opacity-50")}
            />
            {testRec ? "Record another" : "Record a test"}
          </Button>
        )}
        {testRec && (
          <Link
            href={`/recordings/${testRec.id}`}
            className="text-primary-text hover:underline"
          >
            Watch it
          </Link>
        )}
      </div>
      {!required && (
        <p className="text-xs text-warn-text">
          Allow Screen Recording and Microphone first.
        </p>
      )}
    </>
  )
}

// Finish: the brand mark draws itself (the tile, then the ring, then the
// light), then the library opens. With reduced motion it just shows.
function Finish() {
  const t = tokens()
  const f = t.finish
  const still = prefersReducedMotion()
  return (
    <motion.div
      role="status"
      className="flex flex-col items-center gap-4 py-10"
      initial={{ opacity: 0 }}
      animate={{ opacity: 1 }}
      transition={{ duration: t.fast, ease: t.easeOut }}
    >
      {still ? (
        <BrandMark className="size-20" />
      ) : (
        <svg viewBox="0 0 64 64" className="size-20" aria-hidden>
          <motion.rect
            width="64"
            height="64"
            rx="14"
            fill="#18181b"
            style={{ transformBox: "fill-box", originX: 0.5, originY: 0.5 }}
            initial={{ scale: 0.6, opacity: 0 }}
            animate={{ scale: 1, opacity: 1 }}
            transition={{ duration: f / 3, ease: t.easeOut }}
          />
          <motion.circle
            cx="32"
            cy="32"
            r="17"
            fill="none"
            stroke="#fafafa"
            strokeWidth="4"
            strokeLinecap="round"
            transform="rotate(-90 32 32)"
            initial={{ pathLength: 0 }}
            animate={{ pathLength: 1 }}
            transition={{ duration: f / 2, delay: f / 5, ease: t.easeOut }}
          />
          <motion.circle
            cx="32"
            cy="32"
            r="9"
            fill="#e5484d"
            style={{ transformBox: "fill-box", originX: 0.5, originY: 0.5 }}
            initial={{ scale: 0 }}
            animate={{ scale: 1 }}
            transition={{
              duration: f / 3,
              delay: (f * 2) / 3,
              ease: t.easeSpring,
            }}
          />
        </svg>
      )}
      <motion.div
        initial={{ opacity: 0, y: 6 }}
        animate={{ opacity: 1, y: 0 }}
        transition={{
          duration: t.base,
          delay: still ? 0 : f * 0.6,
          ease: t.easeOut,
        }}
      >
        <h2 className="text-xl font-semibold tracking-tight">You're set</h2>
        <p className="text-muted-foreground">Opening your library…</p>
      </motion.div>
    </motion.div>
  )
}

type TestRecording = ReturnType<typeof useTestRecording>

// useTestRecording: the test recording, started here and stopped after a
// few seconds; the new item in the library is the result.
function useTestRecording() {
  const { recorder, items } = useLive()
  // The test recording: started here, stopped after a few seconds; the new
  // item in the library is the result. `running` is cleared as soon as that
  // recording ends, so later recordings (shortcut, menu bar) are left alone.
  const [test, setTest] = React.useState<{
    before: Set<string>
    running: boolean
    // The recorder's error when the test was asked for: a different one
    // while still idle means the recording never started.
    errorBefore: string | null
  } | null>(null)
  const phase = recorder?.phase ?? "idle"
  const lastError = recorder?.lastError ?? null
  const sawRecording = React.useRef(false)
  const endTest = React.useCallback(
    () => setTest((t) => (t ? { ...t, running: false } : t)),
    []
  )
  React.useEffect(() => {
    if (!test?.running) return
    // Started (counting down or recording); back to idle ends it, also when
    // the countdown was cancelled.
    if (phase === "countdown" || phase === "recording" || phase === "paused")
      sawRecording.current = true
    if (phase === "recording" && (recorder?.elapsed ?? 0) >= testSeconds)
      void api.stop().catch(() => {})
    if (sawRecording.current && (phase === "finishing" || phase === "idle"))
      endTest()
    // The app answers "start" before the recording begins, and can give up
    // while still idle (low disk space, no Screen Recording permission, no
    // display): say why and end the test.
    if (
      !sawRecording.current &&
      phase === "idle" &&
      lastError &&
      lastError !== test.errorBefore
    ) {
      toast.error("The test recording didn't start", { description: lastError })
      endTest()
    }
  }, [
    test?.running,
    test?.errorBefore,
    phase,
    recorder?.elapsed,
    lastError,
    endTest,
  ])
  // If nothing happens at all, don't stay "Recording" for good.
  React.useEffect(() => {
    if (!test?.running) return
    const t = setTimeout(() => {
      if (!sawRecording.current) {
        toast.error("The test recording didn't start", {
          description:
            "MacRec didn't begin recording. Check the menu bar for a problem, then try again.",
        })
        endTest()
      }
    }, startTimeoutMs)
    return () => clearTimeout(t)
  }, [test?.running, endTest])
  // While the test runs, "Open MacRec" opens a new tab instead of taking this
  // one away (which would leave the test recording running).
  useBusy(!!test?.running)
  const start = async () => {
    const before = new Set((items ?? []).map((r) => r.id))
    sawRecording.current = false
    const errorBefore = recorder?.lastError ?? null
    const v = await run(() => api.start({ mode: "display" }), {
      error: "Could not start the test recording",
    })
    if (v) setTest({ before, running: true, errorBefore })
  }

  const testRec = test ? items?.find((r) => !test.before.has(r.id)) : undefined
  // After the test ends, the app may still be finishing the file.
  const testing = !!test && !testRec && (test.running || phase === "finishing")

  return { recorder, phase, testing, rec: testRec, start }
}
