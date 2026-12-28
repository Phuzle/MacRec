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
// uploaded recordings, raw captures that have an export, Google Drive copies
// of recordings still on this Mac, and leftover work files. Nothing is picked until the user ticks it, and it asks before
// deleting.
export function FreeUpSpace({ onFreed }: { onFreed?: () => void }) {
  const offer = useFetch(() => api.cleanup())
  const [pickedLocal, setLocal] = React.useState<Set<string>>(new Set())
  const [pickedRaw, setRaw] = React.useState<Set<string>>(new Set())
  const [pickedDriveIds, setDrive] = React.useState<Set<string>>(new Set())
  const [pickedTemp, setTemp] = React.useState(false)
  // The question, set when it opens, so it doesn't change as it fades out.
  const [asking, setAsking] = React.useState(false)
  const [question, setQuestion] = React.useState({ title: "", detail: "" })
  const ref = React.useRef<HTMLElement>(null)
  const focus = useSearchParam("free") === "1"
  React.useEffect(() => {
    if (focus) ref.current?.scrollIntoView({ block: "start" })
  }, [focus, offer.data])

  const o = offer.data
  // Only picks that are still offered count: after a delete (even one that
  // partly failed) the reloaded offer may no longer list some of them.
  const local = only(pickedLocal, o?.uploaded)
  const raw = only(pickedRaw, o?.raws)
  const drive = only(pickedDriveIds, o?.driveCopies)
  const temp = pickedTemp && (o?.temp.count ?? 0) > 0
  const picked = o ? total(o, local, raw, temp) : 0
  const pickedDrive = o ? sum(o.driveCopies, drive) : 0
  const count = local.size + raw.size + drive.size + (temp ? 1 : 0)
  // The local copy and the Drive copy of one recording can't both go: it
  // could be the last copy. Ticking one unticks the other.
  const pickLocal = (s: Set<string>) => {
    setLocal(s)
    setDrive((d) => new Set([...d].filter((id) => !s.has(id))))
  }
  const pickDrive = (s: Set<string>) => {
    setDrive(s)
    setLocal((l) => new Set([...l].filter((id) => !s.has(id))))
  }

  async function confirm() {
    setAsking(false)
    const v = await run(
      () =>
        api.runCleanup({
          deleteLocal: [...local],
          deleteRaw: [...raw],
          deleteDrive: [...drive],
          temp,
        }),
      {
        success: (v) =>
          [
            (v.freedBytes ?? 0) > 0 || !v.freedDriveBytes
              ? `Freed ${bytes(v.freedBytes ?? 0)} on this Mac`
              : null,
            v.freedDriveBytes
              ? `${bytes(v.freedDriveBytes)} in Google Drive`
              : null,
          ]
            .filter(Boolean)
            .join(" and "),
        error: "Could not free up space",
      }
    )
    if (v) {
      setLocal(new Set())
      setRaw(new Set())
      setDrive(new Set())
      setTemp(false)
    }
    // Also after an error: some of it may have been deleted (a Drive copy
    // can fail after the local deletes went through).
    offer.reload()
    onFreed?.()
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
            onChange={pickLocal}
          />
          <Group
            title="Raw captures with an export"
            hint="The export stays. Without the raw capture, a recording can't be exported again or transcribed again."
            items={o.raws}
            picked={raw}
            onChange={setRaw}
          />
          {o.driveCopies.length > 0 && (
            <Group
              title="Google Drive copies of recordings on this Mac"
              hint="Makes room in Google Drive. The recordings stay on this Mac; their Drive links stop working."
              items={o.driveCopies}
              picked={drive}
              onChange={pickDrive}
            />
          )}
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
                {[
                  (picked > 0 || pickedDrive === 0) &&
                    `${bytes(picked)} selected`,
                  pickedDrive > 0 && `${bytes(pickedDrive)} in Google Drive`,
                ]
                  .filter(Boolean)
                  .join(" · ")}
              </span>
            )}
            <Button
              variant="destructive"
              disabled={count === 0}
              onClick={() => {
                setQuestion({
                  title:
                    picked > 0 || pickedDrive === 0
                      ? `Delete ${bytes(picked)} from this Mac${pickedDrive > 0 ? ` and ${bytes(pickedDrive)} from Google Drive` : ""}?`
                      : `Delete ${bytes(pickedDrive)} from Google Drive?`,
                  detail: [
                    local.size > 0 &&
                      `The local copies of ${plural(local.size, "uploaded recording")} (they stay in the cloud).`,
                    raw.size > 0 &&
                      `The raw captures of ${plural(raw.size, "recording")} (their exports stay).`,
                    drive.size > 0 &&
                      `The Google Drive copies of ${plural(drive.size, "recording")} (they stay on this Mac).`,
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

function only(ids: Set<string>, items: CleanupItem[] | undefined) {
  if (!items) return ids
  const offered = new Set(items.map((i) => i.id))
  return new Set([...ids].filter((id) => offered.has(id)))
}

function sum(items: CleanupItem[], ids: Set<string>) {
  return items.filter((i) => ids.has(i.id)).reduce((n, i) => n + i.bytes, 0)
}

// total is what the picks free on this Mac (Drive copies are counted apart).
export function total(
  o: CleanupOffer,
  local: Set<string>,
  raw: Set<string>,
  temp: boolean
) {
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
