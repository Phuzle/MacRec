import * as React from "react"
import { AnimatePresence, motion } from "motion/react"
import {
  CircleIcon,
  LayoutGridIcon,
  ListIcon,
  SearchIcon,
  XIcon,
} from "lucide-react"

import { DeleteDialog } from "@/components/delete-dialog"
import { RecordingCard, type CardActions } from "@/components/recording-card"
import { RecordingList } from "@/components/recording-row"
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
import { api, type Recording, type SearchHit } from "@/lib/api"
import { plural, shortcutKeys } from "@/lib/format"
import { asFilter, counts, filterLabel, filters, visible } from "@/lib/library"
import { setSearchParams, useSearchParam } from "@/lib/router"
import { useFresh, useListMotion } from "@/lib/list-motion"
import { morph, useReveal } from "@/lib/motion"
import { useLive } from "@/lib/use-live"
import { cn } from "@/lib/utils"
import { useRecordingActions } from "@/lib/use-recording-actions"

export function LibraryPage() {
  const { items, settings } = useLive()
  const filter = asFilter(useSearchParam("filter"))
  const urlQuery = useSearchParam("q") ?? ""
  const [query, setQuery] = React.useState(urlQuery)
  // The address changed by itself (a header link, Back): the box follows it.
  // The box's own writes (below) match the query, so they change nothing.
  const [seenUrlQuery, setSeenUrlQuery] = React.useState(urlQuery)
  if (urlQuery !== seenUrlQuery) {
    setSeenUrlQuery(urlQuery)
    if (urlQuery !== query) setQuery(urlQuery)
  }
  const deferred = React.useDeferredValue(query)
  const actions = useRecordingActions()
  const [deleting, setDeleting] = React.useState<Recording | null>(null)
  const [view, setView] = useView()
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

  const said = useTranscriptSearch(deferred)
  const n = items ? counts(items) : undefined
  const shown = items ? visible(items, filter, deferred, said) : undefined
  const reveal = useReveal(!!shown)
  const { stagger, motionFor } = useListMotion(shown, view)
  const fresh = useFresh(items)

  return (
    <>
      <h1 className="sr-only">Library</h1>
      <div className="flex flex-wrap items-center gap-3">
        <h2 className="mr-1 text-lg font-semibold tracking-tight">
          {filter === "all" ? "All recordings" : filterLabel[filter]}
          {items && (
            <span className="ml-2 text-sm font-normal text-muted-foreground tabular-nums">
              {plural(shown?.length ?? 0, "recording")}
            </span>
          )}
        </h2>
        <ToggleGroup
          type="single"
          className="rounded-full p-0.5 well"
          value={filter}
          onValueChange={(v) =>
            v && setSearchParams({ filter: v === "all" ? undefined : v })
          }
          aria-label="Show"
        >
          {filters.map((f) => (
            <ToggleGroupItem
              key={f}
              value={f}
              className="h-7 gap-1.5 rounded-full! border-0 px-3"
            >
              {filterLabel[f]}
              {n && (
                <span className="text-xs text-muted-foreground tabular-nums">
                  {n[f]}
                </span>
              )}
            </ToggleGroupItem>
          ))}
        </ToggleGroup>
        <div className="relative ml-auto w-full sm:w-60">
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
        <ToggleGroup
          type="single"
          className="rounded-full p-0.5 well"
          value={view}
          onValueChange={(v) => v && morph(() => setView(v as View))}
          aria-label="View"
        >
          <ToggleGroupItem
            value="cards"
            aria-label="Cards"
            title="Cards"
            className="size-7 rounded-full! border-0 p-0"
          >
            <LayoutGridIcon className="size-3.5" />
          </ToggleGroupItem>
          <ToggleGroupItem
            value="list"
            aria-label="List"
            title="List"
            className="size-7 rounded-full! border-0 p-0"
          >
            <ListIcon className="size-3.5" />
          </ToggleGroupItem>
        </ToggleGroup>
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
          className={reveal}
          filtered={items!.length > 0}
          query={deferred}
          shortcut={settings?.shortcutRecord}
        />
      ) : view === "list" ? (
        <RecordingList
          className={stagger ? undefined : reveal}
          stagger={stagger}
          motionFor={motionFor}
          fresh={fresh}
          items={shown}
          actions={cardActions}
          canUpload={canUpload}
          said={said}
        />
      ) : (
        <div
          className={cn(
            "relative grid grid-cols-[repeat(auto-fill,minmax(15rem,1fr))] gap-4",
            !stagger && reveal
          )}
        >
          <AnimatePresence mode="popLayout" initial={stagger}>
            {shown.map((r) => (
              <motion.div key={r.id} className="min-w-0" {...motionFor(r)}>
                <RecordingCard
                  recording={r}
                  actions={cardActions}
                  canUpload={canUpload}
                  said={said.get(r.id)?.snippet}
                  className={fresh.has(r.id) ? "motion-highlight" : undefined}
                />
              </motion.div>
            ))}
          </AnimatePresence>
        </div>
      )}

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

// useTranscriptSearch asks the app which recordings' transcripts have every
// word of the query (the text stays on the Mac, not in the list).
function useTranscriptSearch(q: string) {
  const [hits, setHits] = React.useState<{
    q: string
    map: Map<string, SearchHit>
  }>({ q: "", map: new Map() })
  const query = q.trim()
  React.useEffect(() => {
    if (!query) return
    let live = true
    const t = setTimeout(() => {
      api.search(query).then(
        (r) =>
          live &&
          setHits({ q: query, map: new Map(r.hits.map((h) => [h.id, h])) }),
        () => live && setHits({ q: query, map: new Map() })
      )
    }, 150)
    return () => {
      live = false
      clearTimeout(t)
    }
  }, [query])
  return query && hits.q === query ? hits.map : empty
}
const empty = new Map<string, SearchHit>()

export type View = "cards" | "list"

// useView: cards or list, remembered in this browser.
function useView(): [View, (v: View) => void] {
  const [view, setView] = React.useState<View>(() =>
    localStorage.getItem("macrec.view") === "list" ? "list" : "cards"
  )
  return [
    view,
    (v) => {
      localStorage.setItem("macrec.view", v)
      setView(v)
    },
  ]
}

function EmptyLibrary({
  className,
  filtered,
  query,
  shortcut,
}: {
  className?: string
  filtered: boolean
  query: string
  shortcut?: string
}) {
  if (filtered)
    return (
      <Empty className={cn("rounded-2xl glass", className)}>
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
    <Empty className={cn("rounded-2xl glass", className)}>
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
              anywhere to start, or use Record above.
            </>
          ) : (
            "Use Record above, or the menu bar."
          )}
        </EmptyDescription>
      </EmptyHeader>
    </Empty>
  )
}
