import { MicIcon, StarIcon, Volume2Icon } from "lucide-react"
import { AnimatePresence, motion, type MotionProps } from "motion/react"

import {
  recordingActions,
  Thumb,
  type CardActions,
} from "@/components/recording-card"
import { DoneCheck, JobBar, useJustDone } from "@/components/job-progress"
import { StatusChip } from "@/components/status-chip"
import { Button } from "@/components/ui/button"
import {
  Tooltip,
  TooltipContent,
  TooltipTrigger,
} from "@/components/ui/tooltip"
import { type Recording } from "@/lib/api"
import { bytes, duration, when } from "@/lib/format"
import { Link } from "@/lib/router"
import { cn } from "@/lib/utils"

// RecordingList is the library as rows: picture, title, date, length, size,
// state and the actions as icons.
export function RecordingList({
  className,
  items,
  actions,
  canUpload,
  said,
  motionFor,
  fresh,
  stagger = false,
}: {
  className?: string
  items: Recording[]
  actions: CardActions
  canUpload: boolean
  said?: ReadonlyMap<string, { snippet: string }>
  // how each row comes, moves and goes (the library's list motion)
  motionFor?: (r: Recording) => MotionProps
  // recordings that just arrived, to highlight
  fresh?: ReadonlySet<string>
  // rows come in one after another the first time
  stagger?: boolean
}) {
  return (
    <div className={cn("overflow-x-auto rounded-2xl glass", className)}>
      <table className="w-full min-w-[46rem] border-collapse text-sm">
        <thead>
          <tr className="text-left text-xs text-muted-foreground">
            <th className="w-28 px-3 py-2.5 font-normal">
              <span className="sr-only">Picture</span>
            </th>
            <th className="px-2 py-2.5 font-normal">Title</th>
            <th className="px-2 py-2.5 font-normal">Date</th>
            <th className="px-2 py-2.5 font-normal">Length</th>
            <th className="px-2 py-2.5 font-normal">Size</th>
            <th className="px-2 py-2.5 font-normal">State</th>
            <th className="px-3 py-2.5 font-normal">
              <span className="sr-only">Actions</span>
            </th>
          </tr>
        </thead>
        <tbody>
          <AnimatePresence initial={stagger}>
            {items.map((r) => (
              <Row
                key={r.id}
                r={r}
                actions={actions}
                canUpload={canUpload}
                said={said?.get(r.id)?.snippet}
                motion={motionFor?.(r)}
                highlight={fresh?.has(r.id)}
              />
            ))}
          </AnimatePresence>
        </tbody>
      </table>
    </div>
  )
}

function Row({
  r,
  actions,
  canUpload,
  said,
  motion: rowMotion,
  highlight,
}: {
  r: Recording
  actions: CardActions
  canUpload: boolean
  said?: string
  motion?: MotionProps
  highlight?: boolean
}) {
  const href = `/recordings/${encodeURIComponent(r.id)}`
  const done = useJustDone(r)
  return (
    <motion.tr
      {...rowMotion}
      className={cn(
        "group/row border-t border-border hover:bg-foreground/[0.03]",
        highlight && "motion-highlight"
      )}
    >
      <td className="px-3 py-2">
        <Link
          href={href}
          tabIndex={-1}
          aria-hidden
          data-shared-media={r.id}
          className="media-ground relative block aspect-video w-24 overflow-hidden rounded-lg ring-1 ring-white/10"
        >
          <Thumb recording={r} />
          <JobBar recording={r} className="h-0.5" />
          <DoneCheck show={done} className="size-6" />
        </Link>
      </td>
      <td className="w-full max-w-0 px-2 py-2">
        <div className="flex min-w-0 items-center gap-1.5">
          {r.starred && (
            <StarIcon
              className="size-3.5 shrink-0 fill-primary text-primary"
              aria-label="Starred"
            />
          )}
          <Link
            href={href}
            className="truncate font-medium outline-none hover:underline focus-visible:underline"
          >
            {r.title}
          </Link>
          <span className="ml-1 flex shrink-0 items-center gap-1 text-muted-foreground">
            {r.hasMic && <MicIcon aria-label="Microphone" className="size-3" />}
            {r.hasSystem && (
              <Volume2Icon aria-label="System audio" className="size-3" />
            )}
          </span>
        </div>
        {said && (
          <p className="truncate text-xs text-muted-foreground italic">
            “{said}”
          </p>
        )}
      </td>
      <td className="px-2 py-2 whitespace-nowrap text-muted-foreground">
        {when(r.createdAt)}
      </td>
      <td className="px-2 py-2 font-mono text-xs tabular-nums">
        {duration(r.duration)}
      </td>
      <td className="px-2 py-2 font-mono text-xs whitespace-nowrap text-muted-foreground tabular-nums">
        {r.sizeBytes > 0 ? bytes(r.sizeBytes) : "—"}
      </td>
      <td className="px-2 py-2">
        <StatusChip recording={r} />
      </td>
      <td className="px-3 py-2">
        <div className="flex justify-end gap-1">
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
      </td>
    </motion.tr>
  )
}

export function IconAction({
  label,
  icon: Icon,
  onClick,
  danger,
  pressed,
}: {
  label: string
  icon: React.ComponentType<{ className?: string }>
  onClick: () => void
  danger?: boolean
  pressed?: boolean
}) {
  return (
    <Tooltip>
      <TooltipTrigger asChild>
        <Button
          type="button"
          variant="outline"
          size="icon-sm"
          aria-label={label}
          aria-pressed={pressed}
          onClick={onClick}
          className={cn(
            "text-muted-foreground hover:text-foreground",
            danger && "hover:text-bad-text",
            pressed && "text-primary-text"
          )}
        >
          <Icon className={cn("size-3.5", pressed && "fill-current")} />
        </Button>
      </TooltipTrigger>
      <TooltipContent>{label}</TooltipContent>
    </Tooltip>
  )
}
