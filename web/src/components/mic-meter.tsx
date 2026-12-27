import { cn } from "@/lib/utils"

// MicMeter is a level, 0...1, as a row of bars that light up from the left:
// green, then amber near the top, red at the very top.
export function MicMeter({
  level,
  bars = 16,
  className,
  label = "Microphone level",
}: {
  level: number
  bars?: number
  className?: string
  label?: string
}) {
  const lit = Math.round(Math.min(1, Math.max(0, level)) * bars)
  return (
    <div
      role="meter"
      aria-label={label}
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={Math.round(level * 100)}
      className={cn("flex h-4 items-end gap-[3px]", className)}
    >
      {Array.from({ length: bars }, (_, i) => {
        const on = i < lit
        const top =
          i >= bars * 0.9 ? "bg-bad" : i >= bars * 0.7 ? "bg-warn" : "bg-ok"
        return (
          <span
            key={i}
            className={cn(
              "w-1 rounded-full transition-colors duration-75",
              on ? top : "bg-muted-foreground/20"
            )}
            style={{ height: `${40 + (i / bars) * 60}%` }}
          />
        )
      })}
    </div>
  )
}
