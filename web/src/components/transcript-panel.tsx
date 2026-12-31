import * as React from "react"
import { motion } from "motion/react"
import {
  CaptionsIcon,
  CircleAlertIcon,
  CopyIcon,
  DownloadIcon,
  MoreHorizontalIcon,
  RotateCcwIcon,
  SearchIcon,
  XIcon,
} from "lucide-react"

import { Button } from "@/components/ui/button"
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu"
import { Input } from "@/components/ui/input"
import { Progress } from "@/components/ui/progress"
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select"
import { Skeleton } from "@/components/ui/skeleton"
import {
  api,
  isTranscribing,
  type Recording,
  type Speaker,
  type Transcript,
  type Transcription,
} from "@/lib/api"
import { run } from "@/lib/actions"
import { useBusy } from "@/lib/busy"
import { duration as clock } from "@/lib/format"
import {
  activeIndex,
  applyEdits,
  changed,
  isCut,
  matches,
  plainText,
  speakerLabel,
  toPlayer,
  toRaw,
  withParam,
  type Edits,
} from "@/lib/transcript"
import { useFetch } from "@/lib/use-fetch"
import { scrollBehavior, tokens } from "@/lib/motion"
import { cn } from "@/lib/utils"

// TranscriptPanel is the recording's transcript: it follows playback, a click
// on a time seeks there, the text and who spoke can be edited in place, and
// it can be searched.
export function TranscriptPanel({
  recording: r,
  source,
  time,
  onSeek,
  onSaved,
  defaultLanguage,
}: {
  recording: Recording
  // what the player shows: the export's time differs from the raw capture's
  source: "final" | "raw" | "stream"
  time: number
  onSeek: (playerTime: number) => void
  onSaved: () => void
  defaultLanguage: string | null
}) {
  const info = r.transcript
  const done =
    info?.status === "done" || (!!r.media.captions && !isTranscribing(r))
  // Loaded again when the transcript or the export changes: both addresses
  // carry the files' modification times, so a re-export (new cut map), a
  // new transcript or another tab's edit all show here.
  const { data: loaded, error } = useFetch<Transcript | null>(
    () => (done ? api.transcript(r.id) : Promise.resolve(null)),
    [
      r.id,
      done,
      info?.segmentCount,
      info?.status,
      r.media.captions,
      r.media.final,
    ]
  )
  // The last save's answer wins over the load it came after, until the next
  // load.
  const [saved, setSaved] = React.useState<Transcript | null>(null)
  const [savedOver, setSavedOver] = React.useState(loaded)
  if (savedOver !== loaded) {
    setSavedOver(loaded)
    setSaved(null)
  }
  const t = saved ?? loaded ?? null
  const { data: engine } = useFetch(() => api.transcription(), [])
  // A transcript made while this page is open arrives line by line; one
  // that was there already just shows.
  const [madeHere, setMadeHere] = React.useState(false)
  if (!done && isTranscribing(r) && !madeHere) setMadeHere(true)

  return (
    <section aria-label="Transcript" className="flex flex-col gap-3">
      {t && done ? (
        <Loaded
          key={t.createdAt + String(t.edited)}
          arrive={madeHere && !t.edited}
          recording={r}
          transcript={t}
          source={source}
          time={time}
          onSeek={onSeek}
          onSaved={(x) => {
            setSaved(x)
            onSaved()
          }}
          engine={engine}
          defaultLanguage={defaultLanguage}
        />
      ) : (
        <>
          <Heading
            description={
              isTranscribing(r)
                ? "Being transcribed on this Mac."
                : info?.status === "failed"
                  ? "The transcript couldn't be made."
                  : engine && !engine.available
                    ? (engine.reason ??
                      "Transcripts aren't available on this Mac.")
                    : "What was said, as text and captions. Made on this Mac."
            }
          />
          {isTranscribing(r) ? (
            <Working recording={r} />
          ) : done && !error ? (
            <div className="flex flex-col gap-2">
              <Skeleton className="h-5 w-full" />
              <Skeleton className="h-5 w-4/5" />
              <Skeleton className="h-5 w-3/5" />
            </div>
          ) : (
            <>
              {(info?.status === "failed" || error) && (
                <p className="flex gap-2 text-bad-text">
                  <CircleAlertIcon className="mt-0.5 size-4 shrink-0" />
                  {info?.error ?? error}
                </p>
              )}
              {engine?.available && r.hasRaw && (
                <TranscribeControls
                  recording={r}
                  engine={engine}
                  defaultLanguage={defaultLanguage}
                  label={info?.status === "failed" ? "Try again" : "Transcribe"}
                />
              )}
              {engine?.available && !r.hasRaw && (
                <p className="text-muted-foreground">
                  The raw capture isn't on this Mac, so it can't be transcribed.
                </p>
              )}
            </>
          )}
        </>
      )}
    </section>
  )
}

function Heading({
  description,
  actions,
}: {
  description: React.ReactNode
  actions?: React.ReactNode
}) {
  return (
    <div className="flex flex-wrap items-end justify-between gap-2">
      <div>
        <h2 className="section-title">Transcript</h2>
        <p className="text-muted-foreground">{description}</p>
      </div>
      {actions && <div className="flex items-center gap-2">{actions}</div>}
    </div>
  )
}

function Working({ recording: r }: { recording: Recording }) {
  const s = r.transcript?.status
  const label =
    s === "downloading"
      ? "Downloading the speech model"
      : s === "queued"
        ? "Waiting for the export"
        : "Transcribing"
  return (
    <div aria-live="polite">
      <div className="mb-1.5 flex justify-between text-sm">
        <span>{label}</span>
        {s !== "queued" && (
          <span className="text-muted-foreground tabular-nums">
            {Math.round((r.transcript?.progress ?? 0) * 100)}%
          </span>
        )}
      </div>
      <Progress
        value={(r.transcript?.progress ?? 0) * 100}
        aria-label="Transcript progress"
      />
    </div>
  )
}

// TranscribeControls: a language and a button.
function TranscribeControls({
  recording: r,
  engine,
  defaultLanguage,
  label,
  variant = "default",
}: {
  recording: Recording
  engine: Transcription
  defaultLanguage: string | null
  label: string
  variant?: "default" | "outline"
}) {
  const [lang, setLang] = React.useState(defaultLanguage ?? "auto")
  const auto = engine.languages.find((l) => l.id === engine.automatic)
  return (
    <div className="flex flex-wrap items-center gap-2">
      <Select value={lang} onValueChange={setLang}>
        <SelectTrigger className="w-64" aria-label="Language">
          <SelectValue />
        </SelectTrigger>
        <SelectContent>
          <SelectItem value="auto">
            Automatic{auto ? ` (${auto.name})` : ""}
          </SelectItem>
          {engine.languages.map((l) => (
            <SelectItem key={l.id} value={l.id}>
              {l.name}
              {!l.installed && (
                <span className="text-muted-foreground">
                  {" "}
                  · downloads first
                </span>
              )}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>
      <Button
        variant={variant}
        onClick={() =>
          run(
            () =>
              api.transcribe(r.id, lang === "auto" ? {} : { language: lang }),
            { error: "Could not start the transcript" }
          )
        }
      >
        <CaptionsIcon />
        {label}
      </Button>
    </div>
  )
}

function Loaded({
  recording: r,
  transcript: t,
  source,
  time,
  onSeek,
  onSaved,
  engine,
  defaultLanguage,
  arrive = false,
}: {
  recording: Recording
  transcript: Transcript
  source: "final" | "raw" | "stream"
  time: number
  onSeek: (playerTime: number) => void
  onSaved: (t: Transcript) => void
  engine: Transcription | undefined
  defaultLanguage: string | null
  arrive?: boolean
}) {
  const kept = source === "raw" ? null : t.exportKept
  const tk = tokens()
  const [edits, setEdits] = React.useState<Edits>({})
  const [query, setQuery] = React.useState("")
  const [again, setAgain] = React.useState(false)
  const [saving, setSaving] = React.useState(false)
  const dirty = changed(t, edits)
  useBusy(dirty)

  const segments = applyEdits(t, edits)
  const rawNow = toRaw(kept, time)
  const active = activeIndex(t.segments, rawNow)
  const shown = segments
    .map((s, i) => ({ s, i }))
    .filter(({ s }) => matches(s, query))

  // Keep the line being said in view, inside the list only (the page stays
  // put), unless the person is typing in it.
  const list = React.useRef<HTMLOListElement>(null)
  React.useEffect(() => {
    const el = list.current
    if (!el || active < 0 || el.contains(document.activeElement)) return
    const row = el.querySelector<HTMLElement>(`[data-index="${active}"]`)
    if (!row) return
    const top = row.offsetTop - el.offsetTop
    if (
      top < el.scrollTop ||
      top + row.offsetHeight > el.scrollTop + el.clientHeight
    )
      el.scrollTo({
        top: top - el.clientHeight / 3,
        behavior: scrollBehavior(),
      })
  }, [active])
  // Lines that arrive while the panel is open rise in, one after another,
  // once: a search later shows its lines at once.
  const [arriving, setArriving] = React.useState(arrive)
  React.useEffect(() => {
    if (!arriving) return
    const id = setTimeout(() => setArriving(false), 1500)
    return () => clearTimeout(id)
  }, [arriving])

  const save = async () => {
    setSaving(true)
    const v = await run(
      () =>
        api.saveTranscript(
          r.id,
          segments.map(({ id, start, end, text, speaker }) => ({
            id,
            start,
            end,
            text,
            speaker,
          }))
        ),
      { success: "Transcript saved", error: "Could not save the transcript" }
    )
    setSaving(false)
    if (v) {
      setEdits({})
      onSaved(v)
    }
  }

  const edit = (id: string, patch: { text?: string; speaker?: Speaker }) =>
    setEdits((e) => ({ ...e, [id]: { ...e[id], ...patch } }))

  const captionsFile = r.media.captions
    ? withParam(r.media.captions, "media", source === "raw" ? "raw" : "final")
    : null
  // An export from an older MacRec with silences cut: its cut map is unknown,
  // so times here are the raw capture's.
  const unmapped =
    source !== "raw" && !t.exportKept && (r.hasFinal || r.cloudOnly)
  const cutCount = kept ? t.segments.filter((s) => isCut(kept, s)).length : 0

  return (
    <>
      <Heading
        description={
          <>
            {t.segments.length === 0
              ? "No speech was found."
              : `${t.segments.length} lines`}
            {t.edited ? " · edited" : ""}
            {cutCount > 0 ? ` · ${cutCount} cut from the export` : ""}
          </>
        }
        actions={
          <>
            <div className="relative">
              <SearchIcon className="pointer-events-none absolute top-1/2 left-2.5 size-4 -translate-y-1/2 text-muted-foreground" />
              <Input
                type="search"
                value={query}
                onChange={(e) => setQuery(e.target.value)}
                placeholder="Search the transcript"
                aria-label="Search the transcript"
                className="w-56 pl-8"
              />
            </div>
            <DropdownMenu>
              <DropdownMenuTrigger asChild>
                <Button
                  variant="outline"
                  size="icon"
                  aria-label="Transcript actions"
                >
                  <MoreHorizontalIcon />
                </Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent align="end">
                <DropdownMenuItem
                  onSelect={() =>
                    run(
                      () => navigator.clipboard.writeText(plainText(segments)),
                      {
                        success: "Transcript copied",
                        error: "Could not copy the transcript",
                      }
                    )
                  }
                >
                  <CopyIcon />
                  Copy the text
                </DropdownMenuItem>
                {captionsFile && (
                  <DropdownMenuItem asChild>
                    <a href={captionsFile} download={`${r.title}.vtt`}>
                      <DownloadIcon />
                      Download captions (.vtt)
                    </a>
                  </DropdownMenuItem>
                )}
                {engine?.available && r.hasRaw && (
                  <DropdownMenuItem onSelect={() => setAgain(true)}>
                    <RotateCcwIcon />
                    Transcribe again…
                  </DropdownMenuItem>
                )}
              </DropdownMenuContent>
            </DropdownMenu>
          </>
        }
      />
      {unmapped && (
        <p className="flex gap-2 text-sm text-warn-text">
          <CircleAlertIcon className="mt-0.5 size-4 shrink-0" />
          Export again to line the transcript and captions up with the export.
          Until then, the times are the original capture's.
        </p>
      )}
      {r.transcript?.error && (
        <p className="flex gap-2 text-sm text-warn-text">
          <CircleAlertIcon className="mt-0.5 size-4 shrink-0" />
          {r.transcript.error}
        </p>
      )}
      {again && engine && (
        <div className="flex flex-wrap items-center gap-2 rounded-xl border p-3">
          <p className="w-full text-muted-foreground">
            This replaces the transcript{t.edited ? ", and your edits" : ""}.
          </p>
          <TranscribeControls
            recording={r}
            engine={engine}
            defaultLanguage={defaultLanguage}
            label="Transcribe again"
            variant="outline"
          />
          <Button variant="ghost" onClick={() => setAgain(false)}>
            <XIcon />
            Cancel
          </Button>
        </div>
      )}
      {t.segments.length > 0 && (
        <motion.ol
          ref={list}
          layoutScroll
          className="relative isolate flex max-h-96 flex-col overflow-y-auto rounded-xl border p-1"
          aria-label="Lines"
        >
          {shown.length === 0 && (
            <li className="p-3 text-muted-foreground">
              No line has “{query}”.
            </li>
          )}
          {shown.map(({ s, i }) => {
            const cut = isCut(kept, s)
            return (
              <li
                key={s.id}
                data-index={i}
                aria-current={i === active ? "true" : undefined}
                className={cn(
                  "group relative flex items-start gap-2 rounded-lg px-2 py-1.5",
                  cut && "opacity-50",
                  arriving && "motion-line-in"
                )}
                style={
                  arriving
                    ? { animationDelay: `${Math.min(i, 12) * 30}ms` }
                    : undefined
                }
                title={cut ? "Cut from the export" : undefined}
              >
                {/* The highlight on the line being said slides to the next. */}
                {i === active && (
                  <motion.span
                    aria-hidden
                    layoutId={`${r.id}-active-line`}
                    transition={{ duration: tk.base, ease: tk.easeOut }}
                    className="absolute inset-0 -z-10 rounded-lg bg-primary/10"
                  />
                )}
                <button
                  type="button"
                  className="mt-0.5 w-14 shrink-0 text-left font-mono text-xs text-muted-foreground tabular-nums hover:text-foreground"
                  onClick={() => onSeek(toPlayer(kept, s.start))}
                  aria-label={`Play from ${clock(s.start)}`}
                >
                  {clock(toPlayer(kept, s.start))}
                </button>
                <button
                  type="button"
                  className={cn(
                    "mt-0.5 w-14 shrink-0 rounded-md px-1.5 text-left text-xs font-medium",
                    s.speaker === "you"
                      ? "bg-primary/15 text-primary"
                      : "bg-muted text-muted-foreground"
                  )}
                  onClick={() =>
                    edit(s.id, {
                      speaker: s.speaker === "you" ? "others" : "you",
                    })
                  }
                  aria-label={`${speakerLabel[s.speaker]}: change who spoke`}
                  title="Change who spoke"
                >
                  {speakerLabel[s.speaker]}
                </button>
                <textarea
                  value={s.text}
                  rows={1}
                  onChange={(e) => edit(s.id, { text: e.target.value })}
                  aria-label={`Line at ${clock(s.start)}`}
                  className="field-sizing-content min-w-0 flex-1 resize-none rounded-md bg-transparent px-1 outline-none hover:bg-muted/60 focus:bg-muted focus-visible:ring-2 focus-visible:ring-ring/50"
                />
              </li>
            )
          })}
        </motion.ol>
      )}
      {dirty && (
        <div className="flex flex-wrap items-center justify-end gap-2">
          <Button variant="ghost" onClick={() => setEdits({})}>
            Undo changes
          </Button>
          <Button onClick={save} disabled={saving}>
            Save transcript
          </Button>
        </div>
      )}
    </>
  )
}
