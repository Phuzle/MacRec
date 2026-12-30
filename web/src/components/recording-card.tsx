import * as React from "react"
import {
  CloudIcon,
  CloudUploadIcon,
  FolderOpenIcon,
  LinkIcon,
  MicIcon,
  RefreshCwIcon,
  SparklesIcon,
  StarIcon,
  Trash2Icon,
  Volume2Icon,
} from "lucide-react"

import { StatusChip } from "@/components/status-chip"
import { Button } from "@/components/ui/button"
import {
  Tooltip,
  TooltipContent,
  TooltipTrigger,
} from "@/components/ui/tooltip"
import { isBusy, type Recording } from "@/lib/api"
import { bytes, duration, when } from "@/lib/format"
import { plainError } from "@/lib/library"
import { Link } from "@/lib/router"
import { cn } from "@/lib/utils"

export type CardActions = {
  copyLink: (r: Recording) => void
  reveal: (r: Recording) => void
  process: (r: Recording) => void
  upload: (r: Recording) => void
  star: (r: Recording) => void
  remove: (r: Recording) => void
}

// RecordingCard is one recording in the library's grid: its picture, title,
// length, date and state; the actions show on hover or focus.
export function RecordingCard({
  recording: r,
  actions,
  canUpload,
  said,
}: {
  recording: Recording
  actions: CardActions
  canUpload: boolean
  // what was said that matched the library's search
  said?: string
}) {
  const href = `/recordings/${encodeURIComponent(r.id)}`
  const busy = isBusy(r)
  return (
    <article
      aria-label={r.title}
      className="group/card relative flex min-w-0 lift-hover flex-col gap-2.5 rounded-2xl p-1.5 pb-3 glass"
    >
      <div className="media-ground relative aspect-video overflow-hidden rounded-xl shadow-[inset_0_-30px_40px_-20px_rgb(0_0_0/0.6)] ring-1 ring-white/10">
        <Link
          href={href}
          tabIndex={-1}
          aria-hidden
          className="absolute inset-0"
        >
          <Thumb recording={r} />
        </Link>
        <span className="pointer-events-none absolute right-2 bottom-2 rounded-md bg-black/70 px-1.5 py-0.5 text-xs font-medium text-white tabular-nums">
          {duration(r.duration)}
        </span>
        {busy && (
          <div
            className="absolute inset-x-0 bottom-0 h-1 bg-white/15"
            role="progressbar"
            aria-label={`${r.title}: progress`}
            aria-valuenow={Math.round(r.progress * 100)}
            aria-valuemin={0}
            aria-valuemax={100}
          >
            <div
              className="h-full bg-primary transition-[width] duration-300"
              style={{ width: `${Math.round(r.progress * 100)}%` }}
            />
          </div>
        )}
        <button
          type="button"
          onClick={() => actions.star(r)}
          aria-pressed={r.starred}
          aria-label={
            r.starred ? `Remove the star from ${r.title}` : `Star ${r.title}`
          }
          className={cn(
            "absolute top-2 left-2 flex size-7 items-center justify-center rounded-md bg-black/55 text-white backdrop-blur-sm transition-opacity outline-none focus-visible:ring-2 focus-visible:ring-ring",
            r.starred
              ? "opacity-100"
              : "opacity-0 group-focus-within/card:opacity-100 group-hover/card:opacity-100 pointer-coarse:opacity-100"
          )}
        >
          <StarIcon
            className={cn(
              "size-4",
              r.starred && "fill-amber-400 text-amber-400"
            )}
            aria-hidden
          />
        </button>
        <div className="absolute top-2 right-2 flex gap-1 opacity-0 transition-opacity group-focus-within/card:opacity-100 group-hover/card:opacity-100 pointer-coarse:opacity-100">
          {recordingActions(r, actions, canUpload).map((x) => (
            <HoverAction key={x.label} {...x} />
          ))}
        </div>
      </div>
      <div className="flex min-w-0 flex-col gap-1 px-1.5">
        <div className="flex min-w-0 items-start justify-between gap-2">
          <Link
            href={href}
            className="min-w-0 truncate font-medium outline-none hover:underline focus-visible:underline focus-visible:decoration-2"
          >
            {r.title}
          </Link>
          <StatusChip recording={r} className="shrink-0" />
        </div>
        {said && (
          <p className="line-clamp-2 text-xs text-muted-foreground italic">
            “{said}”
          </p>
        )}
        <div className="flex min-w-0 items-center gap-1.5 text-xs text-muted-foreground tabular-nums">
          <span className="truncate">{when(r.createdAt)}</span>
          {r.sizeBytes > 0 && (
            <>
              <span aria-hidden>·</span>
              <span className="shrink-0">{bytes(r.sizeBytes)}</span>
            </>
          )}
          <span className="ml-auto flex shrink-0 items-center gap-1">
            {r.hasMic && <MicIcon aria-label="Microphone" className="size-3" />}
            {r.hasSystem && (
              <Volume2Icon aria-label="System audio" className="size-3" />
            )}
            {r.startedBy && (
              <SparklesIcon
                aria-label={`Recorded for ${r.startedBy.app}`}
                className="size-3 text-primary"
              >
                <title>{`Recorded for ${r.startedBy.app}, an AI agent`}</title>
              </SparklesIcon>
            )}
          </span>
        </div>
        {r.status === "failed" && (
          <p className="line-clamp-2 text-xs text-bad-text">
            {plainError(r.error)}
          </p>
        )}
      </div>
    </article>
  )
}

export type RecordingAction = {
  label: string
  icon: React.ComponentType<{ className?: string }>
  onClick: () => void
  danger?: boolean
}

// recordingActions: the actions that fit this recording, in the order the
// card, the list row and the latest-recording panel show them.
export function recordingActions(
  r: Recording,
  actions: CardActions,
  canUpload: boolean
): RecordingAction[] {
  const busy = isBusy(r)
  const out: RecordingAction[] = []
  if (r.shareLink)
    out.push({
      label: "Copy link",
      icon: LinkIcon,
      onClick: () => actions.copyLink(r),
    })
  if (!r.cloudOnly)
    out.push({
      label: "Show in Finder",
      icon: FolderOpenIcon,
      onClick: () => actions.reveal(r),
    })
  if (r.hasRaw && !busy)
    out.push({
      label: r.hasFinal ? "Export again" : "Export",
      icon: RefreshCwIcon,
      onClick: () => actions.process(r),
    })
  if (canUpload && r.hasFinal && !busy && !r.cloudOnly)
    out.push({
      label: Object.keys(r.links).length ? "Upload again" : "Upload",
      icon: CloudUploadIcon,
      onClick: () => actions.upload(r),
    })
  out.push({
    label: "Delete…",
    icon: Trash2Icon,
    onClick: () => actions.remove(r),
    danger: true,
  })
  return out
}

export function Thumb({ recording: r }: { recording: Recording }) {
  const [broken, setBroken] = React.useState(false)
  if (r.media.thumb && !broken)
    return (
      <img
        src={r.media.thumb}
        alt=""
        loading="lazy"
        decoding="async"
        onError={() => setBroken(true)}
        className="size-full object-cover transition-transform duration-300 group-hover/card:scale-[1.02]"
      />
    )
  return (
    <div className="flex size-full flex-col items-center justify-center gap-1.5 text-white/60">
      <CloudIcon className="size-7" aria-hidden />
      <span className="text-xs">
        {r.cloudOnly ? "In the cloud" : "No preview"}
      </span>
    </div>
  )
}

function HoverAction({
  label,
  icon: Icon,
  onClick,
  danger,
}: {
  label: string
  icon: React.ComponentType<{ className?: string }>
  onClick: () => void
  danger?: boolean
}) {
  return (
    <Tooltip>
      <TooltipTrigger asChild>
        <Button
          type="button"
          size="icon-sm"
          variant="ghost"
          aria-label={label}
          onClick={onClick}
          className={cn(
            "bg-black/55 text-white backdrop-blur-sm hover:bg-black/75 hover:text-white dark:hover:bg-black/75",
            danger && "hover:text-red-300"
          )}
        >
          <Icon className="size-3.5" />
        </Button>
      </TooltipTrigger>
      <TooltipContent>{label}</TooltipContent>
    </Tooltip>
  )
}
