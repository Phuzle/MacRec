import * as React from "react"

import { Button } from "@/components/ui/button"
import { Kbd, KbdGroup } from "@/components/ui/kbd"
import { shortcutFrom, shortcutKeys } from "@/lib/format"
import { cn } from "@/lib/utils"

// ShortcutInput records a key combination: click, press the keys; Escape
// gives up. A global shortcut needs ⌘, ⌥ or ⌃.
export function ShortcutInput({
  value,
  onChange,
  label,
  align = "end",
}: {
  value: string
  onChange: (v: string) => void
  label: string
  align?: "start" | "end"
}) {
  const [listening, setListening] = React.useState(false)
  const [hint, setHint] = React.useState<string>()
  return (
    <div
      className={cn(
        "flex flex-col gap-1",
        align === "end" ? "items-end" : "items-start"
      )}
    >
      <Button
        variant="outline"
        aria-label={`${label}: ${listening ? "press the new keys" : shortcutKeys(value).join(" ")}`}
        className={cn(
          "relative min-w-40 justify-center",
          listening && "border-primary ring-3 ring-ring/30"
        )}
        onClick={() => {
          setListening(true)
          setHint(undefined)
        }}
        onBlur={() => setListening(false)}
        onKeyDown={(e) => {
          if (!listening) return
          e.preventDefault()
          e.stopPropagation()
          if (e.key === "Escape") {
            setListening(false)
            return
          }
          const s = shortcutFrom(e.nativeEvent)
          if (!s) {
            if (!["Meta", "Shift", "Alt", "Control"].includes(e.key))
              setHint("Add ⌘, ⌥ or ⌃")
            return
          }
          setListening(false)
          onChange(s)
        }}
      >
        {listening && (
          <span
            aria-hidden
            data-testid="listening"
            className="motion-listen pointer-events-none absolute rounded-[inherit]"
          />
        )}
        {listening ? (
          <span className="text-muted-foreground">Press the keys…</span>
        ) : (
          <KbdGroup>
            {shortcutKeys(value).map((k, i) => (
              <Kbd key={i}>{k}</Kbd>
            ))}
          </KbdGroup>
        )}
      </Button>
      {hint && listening && (
        <span className="text-xs text-warn-text">{hint}</span>
      )}
    </div>
  )
}
