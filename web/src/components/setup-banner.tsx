import { ArrowRightIcon, SparklesIcon } from "lucide-react"

import { Button } from "@/components/ui/button"
import type { Permissions, Settings } from "@/lib/api"
import { Link } from "@/lib/router"

// What's still missing from the first-run setup: the welcome steps were
// skipped (or never finished), or a permission recording needs is off. The
// mic counts only while recordings use it.
export function setupGaps(
  settings: Settings | null,
  permissions: Permissions | null
): string[] | null {
  if (!settings || !permissions) return null
  const gaps: string[] = []
  if (permissions.screen !== "granted") gaps.push("Screen Recording")
  if (settings.recordMic && permissions.microphone !== "granted")
    gaps.push("Microphone")
  if (!settings.onboarded || gaps.length) return gaps
  return null
}

// SetupBanner sits on top of every page (not the welcome steps themselves)
// until setup is done.
export function SetupBanner({ gaps }: { gaps: string[] }) {
  const missing =
    gaps.length === 0
      ? "A few setup steps are left."
      : `${gaps.join(" and ")} access ${gaps.length > 1 ? "are" : "is"} still off, so MacRec can't record yet.`
  return (
    <div
      role="status"
      className="glass flex flex-wrap items-center gap-x-4 gap-y-2 rounded-2xl py-2.5 pr-2.5 pl-4"
    >
      <span className="grid size-8 shrink-0 place-items-center rounded-full bg-primary/15 text-primary-text">
        <SparklesIcon className="size-4" />
      </span>
      <div className="min-w-0 flex-1">
        <p className="font-medium">Finish setting up MacRec</p>
        <p className="text-sm text-muted-foreground">{missing}</p>
      </div>
      <Button asChild size="sm">
        <Link href="/welcome">
          Continue setup
          <ArrowRightIcon />
        </Link>
      </Button>
    </div>
  )
}
