import * as React from "react"

import type { Trim } from "@/lib/api"
import { clock } from "@/lib/format"
import {
  closest,
  fraction,
  frameTimes,
  fromFraction,
  moveHandle,
} from "@/lib/trim"
import { cn } from "@/lib/utils"

// TrimEditor is a scrubber with two handles over a filmstrip of the
// recording (replaces the Mac's TrimSheet). Dragging or arrow keys move a
// handle; a click on the strip moves the playhead.
export function TrimEditor({
  duration,
  value,
  onChange,
  src,
  currentTime,
  onSeek,
  frames = 10,
}: {
  duration: number
  value: Trim
  onChange: (t: Trim, moved: "start" | "end") => void
  src: string | null
  currentTime?: number
  onSeek?: (t: number) => void
  frames?: number
}) {
  const track = React.useRef<HTMLDivElement>(null)
  const [dragging, setDragging] = React.useState<"start" | "end" | null>(null)
  const strip = useFilmstrip(src, duration, frames)

  const at = (clientX: number) => {
    const box = track.current?.getBoundingClientRect()
    if (!box || box.width === 0) return 0
    return fromFraction((clientX - box.left) / box.width, duration)
  }

  const startDrag = (which: "start" | "end") => (e: React.PointerEvent) => {
    e.preventDefault()
    e.stopPropagation()
    ;(e.currentTarget as HTMLElement).setPointerCapture?.(e.pointerId)
    ;(e.currentTarget as HTMLElement).focus()
    setDragging(which)
  }
  const onMove = (e: React.PointerEvent) => {
    if (!dragging) return
    const next = moveHandle(value, dragging, at(e.clientX), duration)
    onChange(next, dragging)
  }
  const endDrag = () => setDragging(null)

  const onKey = (which: "start" | "end") => (e: React.KeyboardEvent) => {
    const step = e.shiftKey ? 1 : 0.1
    const cur = value[which]
    let to: number | undefined
    if (e.key === "ArrowLeft" || e.key === "ArrowDown") to = cur - step
    else if (e.key === "ArrowRight" || e.key === "ArrowUp") to = cur + step
    else if (e.key === "PageDown") to = cur - 10
    else if (e.key === "PageUp") to = cur + 10
    else if (e.key === "Home") to = 0
    else if (e.key === "End") to = duration
    if (to === undefined) return
    e.preventDefault()
    onChange(moveHandle(value, which, to, duration), which)
  }

  const s = fraction(value.start, duration) * 100
  const en = fraction(value.end, duration) * 100
  const head =
    currentTime === undefined
      ? undefined
      : fraction(currentTime, duration) * 100

  return (
    <div className="flex flex-col gap-2">
      <div
        ref={track}
        className="relative h-16 touch-none select-none"
        onPointerMove={onMove}
        onPointerUp={endDrag}
        onPointerCancel={endDrag}
        onPointerDown={(e) => {
          if (e.button !== 0) return
          const t = at(e.clientX)
          // A click outside the kept part pulls the nearer handle there.
          if (t < value.start || t > value.end) {
            const which = closest(value, t)
            onChange(moveHandle(value, which, t, duration), which)
          } else onSeek?.(t)
        }}
        data-testid="trim-track"
      >
        <div className="media-ground absolute inset-0 flex overflow-hidden rounded-lg">
          {strip.map((url, i) =>
            url ? (
              <img
                key={i}
                src={url}
                alt=""
                className="h-full min-w-0 flex-1 object-cover"
                draggable={false}
              />
            ) : (
              <div
                key={i}
                className="h-full min-w-0 flex-1 border-r border-white/5 bg-white/[0.03]"
              />
            )
          )}
        </div>
        {/* What is cut off is dimmed. */}
        <div
          className="pointer-events-none absolute inset-y-0 left-0 rounded-l-lg bg-background/70"
          style={{ width: `${s}%` }}
        />
        <div
          className="pointer-events-none absolute inset-y-0 right-0 rounded-r-lg bg-background/70"
          style={{ width: `${100 - en}%` }}
        />
        <div
          className="pointer-events-none absolute inset-y-0 rounded-md border-y-[3px] border-primary"
          style={{ left: `${s}%`, right: `${100 - en}%` }}
        />
        {head !== undefined && (
          <div
            className="pointer-events-none absolute -inset-y-1 w-0.5 -translate-x-1/2 rounded-full bg-foreground shadow"
            style={{ left: `${head}%` }}
            aria-hidden
          />
        )}
        <Handle
          which="start"
          pct={s}
          value={value.start}
          duration={duration}
          active={dragging === "start"}
          onPointerDown={startDrag("start")}
          onKeyDown={onKey("start")}
        />
        <Handle
          which="end"
          pct={en}
          value={value.end}
          duration={duration}
          active={dragging === "end"}
          onPointerDown={startDrag("end")}
          onKeyDown={onKey("end")}
        />
      </div>
      <div className="flex items-center justify-between text-xs text-muted-foreground tabular-nums">
        <span>
          Start <span className="text-foreground">{clock(value.start)}</span>
        </span>
        <span>
          Keeps{" "}
          <span className="font-medium text-foreground">
            {clock(value.end - value.start)}
          </span>{" "}
          of {clock(duration)}
        </span>
        <span>
          End <span className="text-foreground">{clock(value.end)}</span>
        </span>
      </div>
    </div>
  )
}

function Handle({
  which,
  pct,
  value,
  duration,
  active,
  onPointerDown,
  onKeyDown,
}: {
  which: "start" | "end"
  pct: number
  value: number
  duration: number
  active: boolean
  onPointerDown: (e: React.PointerEvent) => void
  onKeyDown: (e: React.KeyboardEvent) => void
}) {
  return (
    <div
      role="slider"
      tabIndex={0}
      aria-label={which === "start" ? "Trim start" : "Trim end"}
      aria-valuemin={0}
      aria-valuemax={Math.round(duration * 10) / 10}
      aria-valuenow={Math.round(value * 10) / 10}
      aria-valuetext={clock(value)}
      onPointerDown={onPointerDown}
      onKeyDown={onKeyDown}
      className={cn(
        "group/handle absolute inset-y-0 z-10 flex w-4 cursor-ew-resize items-center justify-center bg-primary transition-[scale,box-shadow] duration-(--motion-fast) ease-out outline-none hover:scale-x-125 focus-visible:ring-3 focus-visible:ring-ring/50",
        which === "start"
          ? "origin-right -translate-x-full rounded-l-md"
          : "origin-left rounded-r-md",
        active && "scale-x-125 ring-3 ring-ring/50 hover:scale-x-125"
      )}
      style={{ left: `${pct}%` }}
    >
      <span
        className={cn(
          "h-6 w-0.5 rounded-full bg-primary-foreground/80 transition-[scale] duration-(--motion-fast) ease-out group-hover/handle:scale-y-125",
          active && "scale-y-150 group-hover/handle:scale-y-150"
        )}
      />
      {/* While a handle moves, its time rides above it. */}
      {active && (
        <span
          aria-hidden
          className={cn(
            "pointer-events-none absolute -top-8 animate-in rounded-md bg-foreground px-1.5 py-0.5 font-mono text-xs text-background tabular-nums shadow duration-(--motion-fast) fade-in-0 zoom-in-90 slide-in-from-bottom-1 motion-reduce:animate-none",
            which === "start" ? "right-0" : "left-0"
          )}
        >
          {clock(value)}
        </span>
      )}
    </div>
  )
}

// useFilmstrip draws `n` frames of the video at src into small pictures, one
// after another, by seeking a hidden <video>. Until (or unless) that works,
// the strip shows empty slots.
export function useFilmstrip(src: string | null, duration: number, n: number) {
  const key = `${src}|${duration}|${n}`
  const [got, setGot] = React.useState<{
    key: string
    frames: (string | null)[]
  }>({ key: "", frames: [] })
  const frames =
    got.key === key ? got.frames : Array<string | null>(n).fill(null)
  React.useEffect(() => {
    if (!src || !(duration > 0) || typeof document === "undefined") return
    let stopped = false
    const video = document.createElement("video")
    video.muted = true
    video.preload = "auto"
    video.playsInline = true
    video.src = src
    const canvas = document.createElement("canvas")
    const ctx = canvas.getContext?.("2d")
    if (!ctx) return
    const once = (ev: string) =>
      new Promise<void>((res, rej) => {
        const ok = () => {
          video.removeEventListener("error", bad)
          res()
        }
        const bad = () => {
          video.removeEventListener(ev, ok)
          rej(new Error("video"))
        }
        video.addEventListener(ev, ok, { once: true })
        video.addEventListener("error", bad, { once: true })
      })
    ;(async () => {
      try {
        if (video.readyState < 1) await once("loadedmetadata")
        const real =
          Number.isFinite(video.duration) && video.duration > 0
            ? video.duration
            : duration
        const h = 90
        const w = Math.round(
          (h * (video.videoWidth || 16)) / (video.videoHeight || 9)
        )
        canvas.width = w
        canvas.height = h
        const times = frameTimes(Math.min(real, duration), n)
        for (let i = 0; i < times.length; i++) {
          if (stopped) return
          video.currentTime = Math.min(times[i], real - 0.05)
          await once("seeked")
          ctx.drawImage(video, 0, 0, w, h)
          const url = canvas.toDataURL("image/jpeg", 0.7)
          setGot((g) => {
            const next =
              g.key === key
                ? g.frames.slice()
                : Array<string | null>(n).fill(null)
            next[i] = url
            return { key, frames: next }
          })
        }
      } catch {
        // No frames: the slots stay empty.
      }
    })()
    return () => {
      stopped = true
      video.removeAttribute("src")
      video.load()
    }
  }, [src, duration, n, key])
  return frames
}
