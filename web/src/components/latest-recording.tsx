import { MicIcon, StarIcon, Volume2Icon } from "lucide-react"

import { recordingActions, type CardActions } from "@/components/recording-card"
import { IconAction } from "@/components/recording-row"
import { StatusChip } from "@/components/status-chip"
import { isBusy, type Recording } from "@/lib/api"
import { bytes, duration, when } from "@/lib/format"
import { Link } from "@/lib/router"

// LatestRecording is the newest recording, large, at the top of the library:
// it plays right here, with its state and actions beside it.
export function LatestRecording({
  recording: r,
  actions,
  canUpload,
}: {
  recording: Recording
  actions: CardActions
  canUpload: boolean
}) {
  const href = `/recordings/${encodeURIComponent(r.id)}`
  const src = r.media.final ?? r.media.stream
  const busy = isBusy(r)
  return (
    <section
      aria-label="Latest recording"
      className="flex flex-wrap items-stretch gap-6 rounded-3xl p-3 glass"
    >
      <div className="relative min-w-0 flex-[2_1_26rem]">
        <div
          aria-hidden
          className="absolute inset-x-[8%] top-[10%] -bottom-[6%] rounded-[2rem] bg-primary/30 blur-[40px]"
        />
        <div className="media-ground relative aspect-video overflow-hidden rounded-2xl shadow-[0_0_0_1px_rgb(255_255_255/0.09),0_20px_40px_-12px_rgb(0_0_0/0.9)]">
          {src ? (
            <video
              key={r.id}
              src={src}
              poster={r.media.thumb ?? undefined}
              controls
              preload="none"
              className="size-full object-contain"
              aria-label={`Play ${r.title}`}
            />
          ) : r.media.thumb ? (
            <img
              src={r.media.thumb}
              alt=""
              className="size-full object-cover"
            />
          ) : null}
        </div>
      </div>
      <div className="flex min-w-0 flex-[1_1_16rem] flex-col gap-3.5 px-1.5 py-2">
        <span className="font-mono text-[11px] tracking-[0.1em] text-primary-text uppercase">
          Latest · {when(r.createdAt)}
        </span>
        <h2 className="text-2xl leading-tight font-semibold tracking-tight break-words">
          <Link
            href={href}
            className="outline-none hover:underline focus-visible:underline"
          >
            {r.title}
          </Link>
        </h2>
        <div className="flex flex-wrap items-center gap-1.5 font-mono text-xs text-muted-foreground">
          <span className="rounded-md bg-foreground/[0.06] px-2 py-1 tabular-nums">
            {duration(r.duration)}
          </span>
          {r.sizeBytes > 0 && (
            <span className="rounded-md bg-foreground/[0.06] px-2 py-1 tabular-nums">
              {bytes(r.sizeBytes)}
            </span>
          )}
          {r.hasMic && (
            <span className="flex items-center gap-1 rounded-md bg-foreground/[0.06] px-2 py-1">
              <MicIcon className="size-3" aria-hidden /> Voice
            </span>
          )}
          {r.hasSystem && (
            <span className="flex items-center gap-1 rounded-md bg-foreground/[0.06] px-2 py-1">
              <Volume2Icon className="size-3" aria-hidden /> System
            </span>
          )}
          <StatusChip recording={r} />
        </div>
        {busy && (
          <div
            className="h-1.5 rounded-full well"
            role="progressbar"
            aria-label={`${r.title}: progress`}
            aria-valuenow={Math.round(r.progress * 100)}
            aria-valuemin={0}
            aria-valuemax={100}
          >
            <div
              className="h-full rounded-full bg-primary shadow-[0_0_10px_var(--primary)] transition-[width] duration-300"
              style={{ width: `${Math.round(r.progress * 100)}%` }}
            />
          </div>
        )}
        <div className="mt-auto flex flex-wrap gap-1.5">
          <IconAction
            label={
              r.starred ? `Remove the star from ${r.title}` : `Star ${r.title}`
            }
            icon={StarIcon}
            onClick={() => actions.star(r)}
            pressed={r.starred}
          />
          {recordingActions(r, actions, canUpload).map((x) => (
            <IconAction key={x.label} {...x} />
          ))}
        </div>
      </div>
    </section>
  )
}
