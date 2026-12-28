import type * as React from "react"
import { CloudIcon, HardDriveIcon } from "lucide-react"

import type { Storage } from "@/lib/api"
import { diskText, diskTone, freeUpSpace } from "@/lib/disk"
import { bytes, plural } from "@/lib/format"
import { Link } from "@/lib/router"
import { cn } from "@/lib/utils"

// StorageSummary is how much room recordings take: on this Mac, in Google
// Drive and in S3 (today's StorageBar).
export function StorageSummary({
  storage,
  className,
}: {
  storage: Storage | undefined
  className?: string
}) {
  if (!storage) return <div className={cn("h-14", className)} />
  const { local, drive, s3, errors } = storage
  const localTotal = local.usedBytes + local.freeBytes
  const tone = diskTone(local.disk)
  const said = local.disk ? diskText(local.disk) : null
  return (
    <div
      className={cn(
        "grid gap-x-8 gap-y-4 sm:grid-cols-2 lg:grid-cols-3",
        className
      )}
      aria-label="Storage"
    >
      <Meter
        icon={HardDriveIcon}
        title="This Mac"
        value={`${bytes(local.usedBytes)} in ${plural(local.count, "recording")}`}
        detail={
          tone ? (
            <>
              {bytes(local.freeBytes)} free{said ? ` · ${said}` : ""}.{" "}
              <Link href={freeUpSpace} className="underline">
                Free up space
              </Link>
            </>
          ) : (
            `${bytes(local.freeBytes)} free`
          )
        }
        fraction={localTotal > 0 ? local.usedBytes / localTotal : 0}
        tone={tone}
      />
      {(drive || errors.drive) && (
        <Meter
          icon={CloudIcon}
          title="Google Drive"
          value={
            drive
              ? `${bytes(drive.appBytes)} in ${plural(drive.appCount, "file")}`
              : "Can't read"
          }
          detail={
            errors.drive ??
            (drive &&
              (drive.limitBytes ? (
                <>
                  account: {bytes(drive.usedBytes)} of {bytes(drive.limitBytes)}
                  {drive.level !== "ok" && (
                    <>
                      {" "}
                      ·{" "}
                      {drive.level === "full"
                        ? "full: the next recording won't fit"
                        : "almost full"}
                      .{" "}
                      <Link href={freeUpSpace} className="underline">
                        Free up space
                      </Link>
                    </>
                  )}
                </>
              ) : (
                `account: ${bytes(drive.usedBytes)}`
              )))
          }
          fraction={
            drive?.limitBytes ? drive.usedBytes / drive.limitBytes : undefined
          }
          tone={
            drive?.level === "full"
              ? "bad"
              : drive?.level === "low"
                ? "warn"
                : null
          }
          error={!!errors.drive}
        />
      )}
      {(s3 || errors.s3) && (
        <Meter
          icon={CloudIcon}
          title="S3"
          value={
            s3
              ? `${bytes(s3.usedBytes)} in ${plural(s3.count, "file")}`
              : "Can't read"
          }
          detail={errors.s3}
          error={!!errors.s3}
        />
      )}
    </div>
  )
}

function Meter({
  icon: Icon,
  title,
  value,
  detail,
  fraction,
  error,
  tone,
}: {
  icon: React.ComponentType<{ className?: string }>
  title: string
  value: string
  detail?: React.ReactNode
  fraction?: number
  error?: boolean
  tone?: "warn" | "bad" | null
}) {
  return (
    <div className="flex min-w-0 flex-col gap-1.5">
      <div className="flex items-center gap-1.5 text-muted-foreground">
        <Icon className="size-3.5" />
        <span>{title}</span>
      </div>
      <div className="font-medium tabular-nums">{value}</div>
      {fraction !== undefined && (
        <div
          className="h-1.5 overflow-hidden rounded-full bg-muted"
          role="meter"
          aria-label={`${title} used`}
          aria-valuemin={0}
          aria-valuemax={100}
          aria-valuenow={Math.round(fraction * 100)}
        >
          <div
            className={cn(
              "h-full rounded-full",
              tone === "bad" || (!tone && fraction > 0.9)
                ? "bg-bad"
                : tone === "warn" || fraction > 0.75
                  ? "bg-warn"
                  : "bg-primary"
            )}
            style={{ width: `${Math.max(2, Math.round(fraction * 100))}%` }}
          />
        </div>
      )}
      {detail && (
        <div
          className={cn(
            "text-xs",
            error || tone === "bad"
              ? "text-bad-text"
              : tone === "warn"
                ? "text-warn-text"
                : "text-muted-foreground"
          )}
        >
          {detail}
        </div>
      )}
    </div>
  )
}
