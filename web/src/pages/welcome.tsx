import * as React from "react"
import { CheckIcon, CircleIcon, RefreshCwIcon, SquareIcon } from "lucide-react"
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
import { api, type PermissionKind } from "@/lib/api"
import { useBusy } from "@/lib/busy"
import { run } from "@/lib/actions"
import { Link, navigate } from "@/lib/router"
import { useFetch } from "@/lib/use-fetch"
import { useLive, useMicPreview } from "@/lib/use-live"
import { useSettings } from "@/lib/use-settings"
import { cn } from "@/lib/utils"

const testSeconds = 5
// How long "start" may take to show a countdown or a recording.
const startTimeoutMs = 10_000

// WelcomePage is the first run (replaces the Mac's Onboarding): each step
// updates by itself as permissions change (SSE), so there is no "check
// again" to press after System Settings.
export function WelcomePage() {
  const { permissions, recorder, items } = useLive()
  const { settings, patch } = useSettings()
  const about = useFetch(() => api.about())
  const micOn = permissions?.microphone === "granted"
  const level = useMicPreview(micOn)

  const required =
    permissions?.screen === "granted" && permissions?.microphone === "granted"
  const ffmpeg = about.data ? !!about.data.ffmpeg : undefined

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
  const startTest = async () => {
    const before = new Set((items ?? []).map((r) => r.id))
    sawRecording.current = false
    const errorBefore = recorder?.lastError ?? null
    const v = await run(() => api.start({ mode: "display" }), {
      error: "Could not start the test recording",
    })
    if (v) setTest({ before, running: true, errorBefore })
  }

  const finish = async () => {
    await patch({ onboarded: true })
    navigate("/")
  }

  const testRec = test ? items?.find((r) => !test.before.has(r.id)) : undefined
  // After the test ends, the app may still be finishing the file.
  const testing = !!test && !testRec && (test.running || phase === "finishing")

  return (
    <div className="mx-auto flex w-full max-w-2xl flex-col gap-8">
      <header className="flex flex-col items-start gap-4">
        <BrandMark className="size-12" />
        <div>
          <h1 className="text-3xl font-semibold tracking-tight">
            Welcome to MacRec
          </h1>
          <p className="mt-1 text-base text-muted-foreground">
            Record your screen, your voice and your calls. Clean audio and
            sharing links come built in. A few things first:
          </p>
        </div>
      </header>

      <ol className="flex flex-col">
        {(["screen", "microphone", "camera"] as PermissionKind[]).map(
          (k, i) => (
            <Step
              key={k}
              n={i + 1}
              done={permissions?.[k] === "granted"}
              title={permissionText[k].title}
              optional={k === "camera"}
            >
              <p className="text-muted-foreground">{permissionText[k].why}</p>
              <div className="flex flex-wrap items-center gap-3">
                <PermissionState value={permissions?.[k]} />
                <FixButton kind={k} value={permissions?.[k]} size="default" />
              </div>
              {k === "screen" && permissions?.screen !== "granted" && (
                <p className="text-xs text-muted-foreground">
                  Already on in System Settings? macOS applies it after MacRec
                  quits and opens again.
                </p>
              )}
              {k === "microphone" && micOn && (
                <div className="flex items-center gap-3">
                  <MicMeter level={level} bars={24} />
                  <span className="text-xs text-muted-foreground">
                    Say something: the bars move.
                  </span>
                </div>
              )}
            </Step>
          )
        )}
        <Step
          n={4}
          done={ffmpeg === true}
          failed={ffmpeg === false}
          title="ffmpeg"
        >
          {ffmpeg === undefined ? (
            <p className="text-muted-foreground">Looking for ffmpeg…</p>
          ) : ffmpeg ? (
            <p className="text-muted-foreground">
              Found {about.data!.ffmpeg!.version} at{" "}
              <code className="font-mono text-xs">
                {about.data!.ffmpeg!.path}
              </code>
              . MacRec uses it to export.
            </p>
          ) : (
            <>
              <p className="text-muted-foreground">
                MacRec needs ffmpeg to export recordings. Install it in
                Terminal:
              </p>
              <pre className="w-fit rounded-lg bg-muted px-3 py-2 font-mono text-xs">
                brew install ffmpeg
              </pre>
              <Button
                variant="outline"
                className="w-fit"
                onClick={about.reload}
              >
                <RefreshCwIcon />
                Check again
              </Button>
            </>
          )}
        </Step>
        <Step n={5} done={!!settings?.shortcutRecord} title="Your shortcut">
          <p className="text-muted-foreground">
            Starts and stops recording from any app. Click it to choose other
            keys.
          </p>
          {settings && (
            <ShortcutInput
              align="start"
              label="Start or stop recording"
              value={settings.shortcutRecord}
              onChange={(v) =>
                patch({ shortcutRecord: v }, { success: "Shortcut changed" })
              }
            />
          )}
        </Step>
        <Step n={6} done={!!testRec} title="A test recording" last>
          <p className="text-muted-foreground">
            Records {testSeconds} seconds of your screen, then stops by itself
            and exports it.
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
                onClick={startTest}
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
                className="text-primary hover:underline"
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
        </Step>
      </ol>

      <footer className="flex flex-wrap items-center justify-between gap-3 border-t pt-5">
        <p className="text-muted-foreground">
          MacRec lives in your menu bar. This page is always at Settings › About
          › First-run setup.
        </p>
        <Button
          size="lg"
          onClick={finish}
          variant={required ? "default" : "outline"}
        >
          {required ? "Done" : "Skip for now"}
        </Button>
      </footer>
    </div>
  )
}

function Step({
  n,
  title,
  done,
  failed,
  optional,
  last,
  children,
}: {
  n: number
  title: string
  done: boolean
  failed?: boolean
  optional?: boolean
  last?: boolean
  children: React.ReactNode
}) {
  return (
    <li
      className="relative flex gap-4 pb-7"
      aria-label={`${title}${done ? ": done" : ""}`}
    >
      {!last && (
        <span
          className="absolute top-8 bottom-1 left-[0.9375rem] w-px bg-border"
          aria-hidden
        />
      )}
      <span
        className={cn(
          "z-0 flex size-8 shrink-0 items-center justify-center rounded-full border text-sm font-medium tabular-nums",
          done
            ? "border-primary bg-primary text-primary-foreground"
            : failed
              ? "border-bad bg-bad-soft text-bad-text"
              : "bg-background text-muted-foreground"
        )}
      >
        {done ? <CheckIcon className="size-4" /> : n}
      </span>
      <div className="flex min-w-0 flex-1 flex-col gap-2 pt-1">
        <h2 className="font-medium">
          {title}
          {optional && (
            <span className="ml-2 text-xs font-normal text-muted-foreground">
              optional
            </span>
          )}
        </h2>
        {children}
      </div>
    </li>
  )
}
