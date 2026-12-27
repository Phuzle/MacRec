import * as React from "react"
import { CircleIcon, SearchIcon, XIcon } from "lucide-react"

import { DeleteDialog } from "@/components/delete-dialog"
import { PageHeader } from "@/components/page"
import { RecordingCard, type CardActions } from "@/components/recording-card"
import { StorageSummary } from "@/components/storage-summary"
import { Button } from "@/components/ui/button"
import {
  Empty,
  EmptyDescription,
  EmptyHeader,
  EmptyMedia,
  EmptyTitle,
} from "@/components/ui/empty"
import { Input } from "@/components/ui/input"
import { Kbd, KbdGroup } from "@/components/ui/kbd"
import { Skeleton } from "@/components/ui/skeleton"
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group"
import { api, type Recording } from "@/lib/api"
import { run } from "@/lib/actions"
import { plural, shortcutKeys } from "@/lib/format"
import { asFilter, counts, filterLabel, filters, visible } from "@/lib/library"
import { setSearchParams, useSearchParam } from "@/lib/router"
import { useFetch } from "@/lib/use-fetch"
import { useLive } from "@/lib/use-live"
import { useRecordingActions } from "@/lib/use-recording-actions"

export function LibraryPage() {
  const { items, settings, recorder } = useLive()
  const filter = asFilter(useSearchParam("filter"))
  const urlQuery = useSearchParam("q") ?? ""
  const [query, setQuery] = React.useState(urlQuery)
  const deferred = React.useDeferredValue(query)
  const actions = useRecordingActions()
  const [deleting, setDeleting] = React.useState<Recording | null>(null)
  const storage = useFetch(() => api.storage(), [items?.length])
  const search = React.useRef<HTMLInputElement>(null)

  // The query goes into the address a moment after typing stops.
  React.useEffect(() => {
    const t = setTimeout(() => setSearchParams({ q: query || undefined }), 300)
    return () => clearTimeout(t)
  }, [query])

  // "/" focuses the search, as in most lists.
  React.useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const t = e.target as HTMLElement
      if (
        e.key !== "/" ||
        e.metaKey ||
        e.ctrlKey ||
        t.closest("input,textarea,select,[contenteditable]")
      )
        return
      e.preventDefault()
      search.current?.focus()
    }
    window.addEventListener("keydown", onKey)
    return () => window.removeEventListener("keydown", onKey)
  }, [])

  const canUpload = !!settings && (settings.uploadDrive || settings.uploadS3)
  const cardActions: CardActions = {
    copyLink: actions.copyLink,
    reveal: actions.reveal,
    process: (r) => actions.process(r),
    upload: (r) => actions.upload(r),
    star: actions.star,
    remove: setDeleting,
  }

  const n = items ? counts(items) : undefined
  const shown = items ? visible(items, filter, deferred) : undefined
  const idle = !recorder || recorder.phase === "idle"

  return (
    <>
      <PageHeader
        title="Library"
        summary={
          items
            ? `${plural(items.length, "recording")}${n?.failed ? `, ${n.failed} failed` : ""}`
            : " "
        }
        actions={
          <Button
            onClick={() =>
              run(() => api.start(), { error: "Could not start recording" })
            }
            disabled={!idle}
          >
            <CircleIcon className="fill-rec text-rec" />
            New recording
          </Button>
        }
      />
      <div className="flex flex-wrap items-center gap-3">
        <ToggleGroup
          type="single"
          variant="outline"
          value={filter}
          onValueChange={(v) =>
            v && setSearchParams({ filter: v === "all" ? undefined : v })
          }
          aria-label="Show"
        >
          {filters.map((f) => (
            <ToggleGroupItem key={f} value={f} className="gap-1.5 px-3">
              {filterLabel[f]}
              {n && (
                <span className="text-xs text-muted-foreground tabular-nums">
                  {n[f]}
                </span>
              )}
            </ToggleGroupItem>
          ))}
        </ToggleGroup>
        <div className="relative ml-auto w-full sm:w-64">
          <SearchIcon
            className="pointer-events-none absolute top-1/2 left-2.5 size-4 -translate-y-1/2 text-muted-foreground"
            aria-hidden
          />
          <Input
            ref={search}
            type="search"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={(e) => e.key === "Escape" && setQuery("")}
            placeholder="Search recordings"
            aria-label="Search recordings"
            className="pr-8 pl-8"
          />
          {query ? (
            <button
              type="button"
              onClick={() => setQuery("")}
              aria-label="Clear the search"
              className="absolute top-1/2 right-2 -translate-y-1/2 rounded text-muted-foreground hover:text-foreground"
            >
              <XIcon className="size-4" />
            </button>
          ) : (
            <Kbd className="pointer-events-none absolute top-1/2 right-2 -translate-y-1/2 max-sm:hidden">
              /
            </Kbd>
          )}
        </div>
      </div>

      {!shown ? (
        <div className="grid grid-cols-[repeat(auto-fill,minmax(15rem,1fr))] gap-x-5 gap-y-7">
          {Array.from({ length: 6 }, (_, i) => (
            <div key={i} className="flex flex-col gap-2.5">
              <Skeleton className="aspect-video rounded-xl" />
              <Skeleton className="h-4 w-2/3" />
            </div>
          ))}
        </div>
      ) : shown.length === 0 ? (
        <EmptyLibrary
          filtered={items!.length > 0}
          query={deferred}
          shortcut={settings?.shortcutRecord}
        />
      ) : (
        <div className="grid grid-cols-[repeat(auto-fill,minmax(15rem,1fr))] gap-x-5 gap-y-7">
          {shown.map((r) => (
            <RecordingCard
              key={r.id}
              recording={r}
              actions={cardActions}
              canUpload={canUpload}
            />
          ))}
        </div>
      )}

      <section
        aria-label="Storage"
        className="mt-auto flex flex-col gap-3 border-t pt-5"
      >
        <h2 className="section-title">Storage</h2>
        <StorageSummary storage={storage.data} />
      </section>

      <DeleteDialog
        recording={deleting}
        open={!!deleting}
        onOpenChange={(o) => !o && setDeleting(null)}
        onConfirm={(cloud) => {
          const r = deleting
          setDeleting(null)
          if (r) void actions.remove(r, cloud)
        }}
      />
    </>
  )
}

function EmptyLibrary({
  filtered,
  query,
  shortcut,
}: {
  filtered: boolean
  query: string
  shortcut?: string
}) {
  if (filtered)
    return (
      <Empty className="border">
        <EmptyHeader>
          <EmptyTitle>Nothing here</EmptyTitle>
          <EmptyDescription>
            {query
              ? `No recording matches “${query}”.`
              : "No recording fits this filter yet."}
          </EmptyDescription>
        </EmptyHeader>
      </Empty>
    )
  return (
    <Empty className="border">
      <EmptyHeader>
        <EmptyMedia variant="icon">
          <CircleIcon className="fill-rec text-rec" />
        </EmptyMedia>
        <EmptyTitle>No recordings yet</EmptyTitle>
        <EmptyDescription>
          {shortcut ? (
            <>
              Press{" "}
              <KbdGroup>
                {shortcutKeys(shortcut).map((k) => (
                  <Kbd key={k}>{k}</Kbd>
                ))}
              </KbdGroup>{" "}
              anywhere to start, or use New recording above.
            </>
          ) : (
            "Use New recording above, or the menu bar."
          )}
        </EmptyDescription>
      </EmptyHeader>
    </Empty>
  )
}
