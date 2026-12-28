import * as React from "react"
import { Trash2Icon } from "lucide-react"

import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog"
import { Button } from "@/components/ui/button"
import { Checkbox } from "@/components/ui/checkbox"
import { api, type CleanupItem, type CleanupOffer } from "@/lib/api"
import { run } from "@/lib/actions"
import { bytes, plural } from "@/lib/format"
import { useSearchParam } from "@/lib/router"
import { useFetch } from "@/lib/use-fetch"

// FreeUpSpace lists what can go to make room, biggest first: local copies of
// uploaded recordings, raw captures that have an export, and leftover work
// files. Nothing is picked until the user ticks it, and it asks before
// deleting.
export function FreeUpSpace({ onFreed }: { onFreed?: () => void }) {
  const offer = useFetch(() => api.cleanup())
  const [local, setLocal] = React.useState<Set<string>>(new Set())
  const [raw, setRaw] = React.useState<Set<string>>(new Set())
  const [temp, setTemp] = React.useState(false)
  // The question, set when it opens, so it doesn't change as it fades out.
  const [asking, setAsking] = React.useState(false)
  const [question, setQuestion] = React.useState({ title: "", detail: "" })
  const ref = React.useRef<HTMLElement>(null)
  const focus = useSearchParam("free") === "1"
  React.useEffect(() => {
    if (focus) ref.current?.scrollIntoView({ block: "start" })
  }, [focus, offer.data])

  const o = offer.data
  const picked = o ? total(o, local, raw, temp) : 0
  const count = local.size + raw.size + (temp ? 1 : 0)

  async function confirm() {
    setAsking(false)
    const v = await run(
      () =>
        api.runCleanup({
          deleteLocal: [...local],
          deleteRaw: [...raw],
          temp,
        }),
      {
        success: (v) => `Freed ${bytes(v.freedBytes ?? 0)}`,
        error: "Could not free up space",
      }
    )
    if (v) {
      setLocal(new Set())
      setRaw(new Set())
      setTemp(false)
      offer.reload()
      onFreed?.()
    }
  }

  return (
    <section
      ref={ref}
      aria-label="Free up space"
      className="flex scroll-mt-20 flex-col gap-3"
    >
      <div>
        <h2 className="section-title">Free up space</h2>
        <p className="text-muted-foreground">
          Pick what can go. Nothing is deleted until you confirm.
        </p>
      </div>
      {offer.error && <p className="text-bad-text">{offer.error}</p>}
      {o && (
        <div className="flex flex-col gap-4 border-y py-4">
          <Group
            title="Uploaded recordings on this Mac"
            hint="They stay in the cloud and play from there."
            items={o.uploaded}
            picked={local}
            onChange={setLocal}
          />
          <Group
            title="Raw captures with an export"
            hint="The export stays. Without the raw capture, a recording can't be exported again or transcribed again."
            items={o.raws}
            picked={raw}
            onChange={setRaw}
          />
          <div className="flex flex-col gap-2">
            <h3 className="font-medium">Leftover work files</h3>
            {o.temp.count === 0 ? (
              <p className="text-muted-foreground">None.</p>
            ) : (
              <label className="flex items-center gap-3">
                <Checkbox
                  checked={temp}
                  onCheckedChange={(v) => setTemp(v === true)}
                />
                <span className="flex-1">
                  {plural(o.temp.count, "file")} from exports and transcripts
                  that didn't finish
                </span>
                <span className="font-mono text-sm tabular-nums">
                  {bytes(o.temp.bytes)}
                </span>
              </label>
            )}
          </div>
          <div className="flex items-center justify-end gap-3">
            {count > 0 && (
              <span className="text-muted-foreground">
                {bytes(picked)} selected
              </span>
            )}
            <Button
              variant="destructive"
              disabled={count === 0}
              onClick={() => {
                setQuestion({
                  title: `Delete ${bytes(picked)} from this Mac?`,
                  detail: [
                    local.size > 0 &&
                      `The local copies of ${plural(local.size, "uploaded recording")} (they stay in the cloud).`,
                    raw.size > 0 &&
                      `The raw captures of ${plural(raw.size, "recording")} (their exports stay).`,
                    temp && "Leftover work files.",
                    "This can't be undone.",
                  ]
                    .filter(Boolean)
                    .join(" "),
                })
                setAsking(true)
              }}
            >
              <Trash2Icon />
              Delete selected
            </Button>
          </div>
        </div>
      )}
      <AlertDialog open={asking} onOpenChange={setAsking}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>{question.title}</AlertDialogTitle>
            <AlertDialogDescription>{question.detail}</AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancel</AlertDialogCancel>
            <AlertDialogAction variant="destructive" onClick={confirm}>
              Delete
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </section>
  )
}

export function total(
  o: CleanupOffer,
  local: Set<string>,
  raw: Set<string>,
  temp: boolean
) {
  const sum = (items: CleanupItem[], ids: Set<string>) =>
    items.filter((i) => ids.has(i.id)).reduce((n, i) => n + i.bytes, 0)
  return sum(o.uploaded, local) + sum(o.raws, raw) + (temp ? o.temp.bytes : 0)
}

function Group({
  title,
  hint,
  items,
  picked,
  onChange,
}: {
  title: string
  hint: string
  items: CleanupItem[]
  picked: Set<string>
  onChange: (s: Set<string>) => void
}) {
  const all = items.length > 0 && items.every((i) => picked.has(i.id))
  return (
    <div className="flex flex-col gap-2">
      <div className="flex items-start justify-between gap-3">
        <div>
          <h3 className="font-medium">{title}</h3>
          <p className="text-sm text-muted-foreground">{hint}</p>
        </div>
        {items.length > 1 && (
          <Button
            variant="ghost"
            size="sm"
            onClick={() =>
              onChange(all ? new Set() : new Set(items.map((i) => i.id)))
            }
          >
            {all ? "Select none" : "Select all"}
          </Button>
        )}
      </div>
      {items.length === 0 ? (
        <p className="text-muted-foreground">None.</p>
      ) : (
        <ul className="flex flex-col gap-1.5">
          {items.map((i) => (
            <li key={i.id}>
              <label className="flex items-center gap-3">
                <Checkbox
                  checked={picked.has(i.id)}
                  aria-label={i.title}
                  onCheckedChange={(v) => {
                    const n = new Set(picked)
                    if (v === true) n.add(i.id)
                    else n.delete(i.id)
                    onChange(n)
                  }}
                />
                <span className="min-w-0 flex-1 truncate">{i.title}</span>
                <span className="font-mono text-sm tabular-nums">
                  {bytes(i.bytes)}
                </span>
              </label>
            </li>
          ))}
        </ul>
      )}
    </div>
  )
}
