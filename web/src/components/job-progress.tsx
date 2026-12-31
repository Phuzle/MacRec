import * as React from "react"
import { LoaderCircleIcon, XIcon } from "lucide-react"
import { AnimatePresence, motion } from "motion/react"

import { Button } from "@/components/ui/button"
import { Progress } from "@/components/ui/progress"

import { isBusy, type Recording } from "@/lib/api"
import { tokens } from "@/lib/motion"
import { cn } from "@/lib/utils"

// useJustDone is true for a moment after a recording's job (export, upload,
// download, transcript) finishes well, for the check on its picture.
export function useJustDone(r: Recording) {
  const busy = isBusy(r)
  const [wasBusy, setWasBusy] = React.useState(busy)
  const [done, setDone] = React.useState(false)
  if (busy !== wasBusy) {
    setWasBusy(busy)
    setDone(wasBusy && !busy && r.status !== "failed")
  }
  React.useEffect(() => {
    if (!done) return
    const t = setTimeout(() => setDone(false), 1400)
    return () => clearTimeout(t)
  }, [done])
  return done
}

// JobBar is the thin progress bar along the bottom of a recording's
// picture: it fills by scaling (no layout), a light runs along it while the
// job goes, and it fades out when the job ends.
export function JobBar({
  recording: r,
  className,
  label,
}: {
  recording: Recording
  className?: string
  label?: string
}) {
  const t = tokens()
  const busy = isBusy(r)
  const pct = Math.round(r.progress * 100)
  return (
    <AnimatePresence>
      {busy && (
        <motion.div
          key="bar"
          className={cn("absolute inset-x-0 bottom-0 bg-white/15", className)}
          role={label ? "progressbar" : undefined}
          aria-hidden={label ? undefined : true}
          aria-label={label}
          aria-valuenow={label ? pct : undefined}
          aria-valuemin={label ? 0 : undefined}
          aria-valuemax={label ? 100 : undefined}
          initial={{ opacity: 0 }}
          animate={{ opacity: 1 }}
          exit={{
            opacity: 0,
            transition: { duration: t.base, ease: t.easeIn },
          }}
          transition={{ duration: t.fast, ease: t.easeOut }}
        >
          <div
            className="motion-shimmer h-full origin-left bg-primary transition-transform duration-(--motion-slow) ease-out"
            style={{ transform: `scaleX(${Math.max(0.02, r.progress)})` }}
          />
        </motion.div>
      )}
    </AnimatePresence>
  )
}

// DoneCheck: a green check that pops onto the picture and draws itself when
// a job ends, then goes.
export function DoneCheck({
  show,
  className,
}: {
  show: boolean
  className?: string
}) {
  const t = tokens()
  return (
    <AnimatePresence>
      {show && (
        <motion.span
          key="done"
          role="status"
          className={cn(
            "pointer-events-none absolute inset-0 m-auto flex size-10 items-center justify-center rounded-full bg-ok text-white shadow-[0_6px_24px_-6px_var(--ok)]",
            className
          )}
          initial={{ opacity: 0, scale: 0.6 }}
          animate={{ opacity: 1, scale: 1 }}
          exit={{
            opacity: 0,
            scale: 0.9,
            transition: { duration: t.base, ease: t.easeIn },
          }}
          transition={{ duration: t.base, ease: t.easeSpring }}
        >
          <svg
            viewBox="0 0 24 24"
            className="size-1/2"
            fill="none"
            stroke="currentColor"
            strokeWidth={3}
            strokeLinecap="round"
            strokeLinejoin="round"
            aria-hidden
          >
            <motion.path
              d="M20 6 9 17l-5-5"
              initial={{ pathLength: 0 }}
              animate={{ pathLength: 1 }}
              transition={{
                duration: t.base,
                ease: t.easeOut,
                delay: t.fast / 2,
              }}
            />
          </svg>
          <span className="sr-only">Done</span>
        </motion.span>
      )}
    </AnimatePresence>
  )
}

// JobPanel is the progress panel above a recording's player. While the job
// runs, a spinner turns beside the bar; when it ends well the spinner gives
// way to a check, the bar fills, and the panel goes a moment later.
export function JobPanel({
  recording: r,
  label,
  progress,
  onCancel,
}: {
  recording: Recording
  label: string
  progress: number
  onCancel: () => void
}) {
  const t = tokens()
  const busy = isBusy(r)
  const done = useJustDone(r)
  // The last job's name, kept for the moment after it ends.
  const [last, setLast] = React.useState(label)
  if (busy && label !== last) setLast(label)
  const pct = done ? 100 : Math.round(progress * 100)
  return (
    <AnimatePresence initial={false}>
      {(busy || done) && (
        <motion.div
          key="job"
          className="flex items-center gap-3 rounded-xl border p-3"
          aria-live="polite"
          initial={{ opacity: 0, y: -4 }}
          animate={{ opacity: 1, y: 0 }}
          exit={{
            opacity: 0,
            y: -4,
            transition: { duration: t.exit, ease: t.easeIn },
          }}
          transition={{ duration: t.base, ease: t.easeOut }}
        >
          <span className="relative grid size-5 shrink-0 place-items-center">
            <AnimatePresence initial={false}>
              {busy && (
                <motion.span
                  key="spin"
                  className="absolute inset-0 grid place-items-center text-muted-foreground"
                  exit={{
                    opacity: 0,
                    scale: 0.5,
                    transition: { duration: t.exit, ease: t.easeIn },
                  }}
                >
                  <LoaderCircleIcon
                    aria-hidden
                    className="size-4 animate-spin"
                  />
                </motion.span>
              )}
            </AnimatePresence>
            <DoneCheck show={done} className="inset-0 m-0 size-5 shadow-none" />
          </span>
          <div className="min-w-0 flex-1">
            <div className="mb-1.5 flex justify-between text-sm">
              <span className="font-medium">
                {done ? `${last}: done` : label}
              </span>
              <span className="text-muted-foreground tabular-nums">{pct}%</span>
            </div>
            <Progress value={pct} aria-label="Progress" />
          </div>
          <Button
            variant="outline"
            size="sm"
            onClick={onCancel}
            disabled={!busy}
            className={cn(
              "transition-[opacity,scale]",
              !busy && "pointer-events-none disabled:opacity-0"
            )}
          >
            <XIcon />
            Cancel
          </Button>
        </motion.div>
      )}
    </AnimatePresence>
  )
}
