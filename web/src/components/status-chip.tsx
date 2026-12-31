import {
  CircleAlertIcon,
  CircleCheckIcon,
  CircleDashedIcon,
  CloudIcon,
  LoaderCircleIcon,
} from "lucide-react"

import type { Recording } from "@/lib/api"
import { status, type Tone } from "@/lib/library"
import { cn } from "@/lib/utils"

const toneClass: Record<Tone, string> = {
  ok: "bg-ok-soft text-ok-text",
  warn: "bg-warn-soft text-warn-text",
  bad: "bg-bad-soft text-bad-text",
  busy: "bg-warn-soft text-warn-text",
  idle: "bg-muted text-muted-foreground",
}

export function StatusChip({
  recording,
  className,
}: {
  recording: Recording
  className?: string
}) {
  const s = status(recording)
  const Icon =
    s.tone === "bad"
      ? CircleAlertIcon
      : s.tone === "busy"
        ? LoaderCircleIcon
        : recording.cloudOnly
          ? CloudIcon
          : s.tone === "ok"
            ? CircleCheckIcon
            : CircleDashedIcon
  const pct =
    s.tone === "busy" ? ` ${Math.round(recording.progress * 100)}%` : ""
  return (
    <span
      data-tone={s.tone}
      className={cn(
        "inline-flex h-5 items-center gap-1 rounded-full px-2 text-xs font-medium whitespace-nowrap tabular-nums transition-[background-color,color] duration-(--motion-base) ease-out",
        toneClass[s.tone],
        className
      )}
    >
      {/* A new state's icon pops in; the colours ease across. */}
      <span
        key={`${s.tone}-${!!recording.cloudOnly}`}
        className="inline-flex animate-in duration-(--motion-fast) fade-in-0 zoom-in-50 motion-reduce:animate-none"
      >
        <Icon
          aria-hidden
          className={cn("size-3", s.tone === "busy" && "animate-spin")}
        />
      </span>
      {s.label}
      {pct}
    </span>
  )
}
