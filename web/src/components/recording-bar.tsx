import { PauseIcon, PlayIcon, SquareIcon, XIcon } from "lucide-react"

import { MicMeter } from "@/components/mic-meter"
import { Button } from "@/components/ui/button"
import { api, type RecorderState } from "@/lib/api"
import { run } from "@/lib/actions"
import { diskText } from "@/lib/disk"
import { cn } from "@/lib/utils"

// RecordingBar is the slim bar over every page while recording: the live
// timer (the same text as the menu bar and HUD), the mic level, pause and
// stop. During the countdown it can cancel.
export function RecordingBar({
  state,
  mic,
}: {
  state: RecorderState | null
  mic: number
}) {
  if (!state || state.phase === "idle") return null
  const { phase } = state
  return (
    <div
      role="region"
      aria-label="Recording"
      className={cn(
        "sticky top-0 z-30 flex h-10 shrink-0 items-center gap-3 border-b px-3 text-sm lg:px-4",
        phase === "paused"
          ? "bg-warn-soft"
          : "bg-[color-mix(in_oklab,var(--rec)_10%,var(--background))]"
      )}
    >
      <span
        className={cn(
          "size-2.5 shrink-0 rounded-full",
          phase === "paused" ? "bg-warn" : "rec-dot bg-rec"
        )}
        aria-hidden
      />
      <span className="font-medium" aria-live="polite">
        {phase === "countdown"
          ? `Starting in ${state.countdown ?? 0}…`
          : phase === "paused"
            ? "Paused"
            : phase === "finishing"
              ? "Saving…"
              : "Recording"}
      </span>
      {(phase === "recording" || phase === "paused") && (
        <span
          className="inline-block w-[8ch] font-mono text-sm font-medium tabular-nums"
          aria-label={`Elapsed ${state.elapsedText}`}
        >
          {state.elapsedText}
        </span>
      )}
      {phase === "recording" && (
        <MicMeter level={mic} bars={10} className="max-sm:hidden" />
      )}
      {(phase === "recording" || phase === "paused") &&
        state.storage &&
        state.storage.level !== "ok" && (
          <span
            role="status"
            className={cn(
              "truncate text-xs font-medium",
              state.storage.level === "low" ? "text-warn-text" : "text-bad-text"
            )}
          >
            {diskText(state.storage, true)}
            {state.storage.level !== "low" &&
              ". MacRec stops and saves before it's full"}
          </span>
        )}
      {(phase === "recording" || phase === "paused") &&
        state.liveExport?.text && (
          <span
            className={cn(
              "truncate text-xs max-lg:hidden",
              state.liveExport.status === "waiting"
                ? "text-warn-text"
                : "text-muted-foreground"
            )}
          >
            {state.liveExport.text}
          </span>
        )}
      {state.mic.warning && (
        <span className="truncate text-xs text-warn-text max-md:hidden">
          {state.mic.warning}
        </span>
      )}
      <div className="ml-auto flex items-center gap-1.5">
        {phase === "countdown" && (
          <Button
            size="sm"
            variant="ghost"
            onClick={() =>
              run(() => api.cancel(), { error: "Could not cancel" })
            }
          >
            <XIcon />
            Cancel
          </Button>
        )}
        {phase === "recording" && (
          <Button
            size="sm"
            variant="ghost"
            onClick={() => run(() => api.pause(), { error: "Could not pause" })}
          >
            <PauseIcon />
            <span className="max-sm:sr-only">Pause</span>
          </Button>
        )}
        {phase === "paused" && (
          <Button
            size="sm"
            variant="ghost"
            onClick={() =>
              run(() => api.resume(), { error: "Could not resume" })
            }
          >
            <PlayIcon />
            <span className="max-sm:sr-only">Resume</span>
          </Button>
        )}
        {(phase === "recording" || phase === "paused") && (
          <Button
            size="sm"
            className="bg-rec text-white hover:bg-rec/85"
            onClick={() =>
              run(() => api.stop(), { error: "Could not stop the recording" })
            }
          >
            <SquareIcon className="fill-current" />
            Stop
          </Button>
        )}
      </div>
    </div>
  )
}
