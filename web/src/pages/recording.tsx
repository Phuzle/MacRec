import * as React from "react"
import {
  ArrowLeftIcon,
  CircleAlertIcon,
  CloudDownloadIcon,
  CloudOffIcon,
  CloudUploadIcon,
  CopyIcon,
  ExternalLinkIcon,
  FileTextIcon,
  FolderOpenIcon,
  InfoIcon,
  MoreHorizontalIcon,
  PlayIcon,
  RefreshCwIcon,
  RotateCcwIcon,
  StarIcon,
  Trash2Icon,
  XIcon,
} from "lucide-react"

import { DeleteDialog } from "@/components/delete-dialog"
import { LogDialog } from "@/components/log-dialog"
import { Facts, PageHeader } from "@/components/page"
import { StatusChip } from "@/components/status-chip"
import { TranscriptPanel } from "@/components/transcript-panel"
import { TrimEditor } from "@/components/trim-editor"
import { VideoPlayer } from "@/components/video-player"
import { useBusy } from "@/lib/busy"
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert"
import { Button } from "@/components/ui/button"
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu"
import {
  Empty,
  EmptyDescription,
  EmptyHeader,
  EmptyTitle,
} from "@/components/ui/empty"
import { Progress } from "@/components/ui/progress"
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select"
import { Skeleton } from "@/components/ui/skeleton"
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group"
import {
  api,
  ApiError,
  isBusy,
  isTranscribing,
  type Destination,
  type ExportProfile,
  type Recording,
  type Trim,
} from "@/lib/api"
import { errorText, run } from "@/lib/actions"
import { bytes, duration as durationText, when } from "@/lib/format"
import { profiles } from "@/lib/options"
import { goBack, Link, navigate, plainClick } from "@/lib/router"
import { plainError } from "@/lib/library"
import { isWhole, toSave } from "@/lib/trim"
import { playbackSpot, type Spot } from "@/lib/player"
import { withParam } from "@/lib/transcript"
import { useReveal } from "@/lib/motion"
import { useLive } from "@/lib/use-live"
import {
  destinationName,
  useRecordingActions,
} from "@/lib/use-recording-actions"
import { cn } from "@/lib/utils"

export function RecordingPage({ id }: { id: string }) {
  const { items, settings, put } = useLive()
  const r = items?.find((x) => x.id === id)
  // Why the lookup below failed, for this id only: "gone" is a 404; anything
  // else (the app not answering, an error) can be tried again.
  const [failed, setFailed] = React.useState<{
    id: string
    gone: boolean
    message: string
  } | null>(null)
  const [attempt, setAttempt] = React.useState(0)
  const failure = failed?.id === id ? failed : null
  const reveal = useReveal(!!r)

  // A recording the list doesn't have (yet): ask for it alone.
  React.useEffect(() => {
    if (!items || r) return
    let live = true
    api.recording(id).then(
      (x) => live && put(x),
      (e: unknown) =>
        live &&
        setFailed({
          id,
          gone: e instanceof ApiError && e.status === 404,
          message: errorText(e).title,
        })
    )
    return () => {
      live = false
    }
  }, [id, items, r, put, attempt])

  if (!r)
    return failure ? (
      <Empty className="border">
        <EmptyHeader>
          <EmptyTitle>
            {failure.gone
              ? "This recording is gone"
              : "Couldn't load this recording"}
          </EmptyTitle>
          <EmptyDescription>
            {failure.gone
              ? "It was deleted, or the link is wrong."
              : failure.message}
          </EmptyDescription>
        </EmptyHeader>
        <div className="flex gap-2">
          {!failure.gone && (
            <Button
              onClick={() => {
                setFailed(null)
                setAttempt((n) => n + 1)
              }}
            >
              Try again
            </Button>
          )}
          <Button variant="outline" asChild>
            <Link href="/">Back to the library</Link>
          </Button>
        </div>
      </Empty>
    ) : (
      <div className="flex flex-col gap-4">
        <Skeleton className="h-8 w-80" />
        <Skeleton className="aspect-video w-full rounded-xl" />
      </div>
    )
  return (
    <div className={cn("flex flex-col gap-6", reveal)}>
      <RecordingView
        key={r.id}
        recording={r}
        defaultProfile={settings?.exportProfile ?? "share"}
        defaultLanguage={settings?.transcribeLanguage ?? null}
        destinationsOn={{
          s3: !!settings?.uploadS3,
          drive: !!settings?.uploadDrive,
        }}
      />
    </div>
  )
}

function RecordingView({
  recording: r,
  defaultProfile,
  defaultLanguage,
  destinationsOn,
}: {
  recording: Recording
  defaultProfile: ExportProfile
  defaultLanguage: string | null
  destinationsOn: Record<Destination, boolean>
}) {
  const actions = useRecordingActions()
  const { put } = useLive()
  const busy = isBusy(r)
  const video = React.useRef<HTMLVideoElement>(null)
  const [source, setSource] = React.useState<"final" | "raw" | "stream">(
    r.media.final ? "final" : r.media.raw ? "raw" : "stream"
  )
  const src = r.media[source] ?? r.media.final ?? r.media.raw ?? r.media.stream
  const [videoDuration, setVideoDuration] = React.useState<number>()
  const [time, setTime] = React.useState(0)
  // The trim is on the raw capture's timeline, the length the server checks
  // it against; the export playing at first is already trimmed (shorter).
  const length = r.duration > 0 ? r.duration : (videoDuration ?? 0)
  const saved: Trim = r.trim
    ? {
        start: Math.min(r.trim.start, length),
        end: Math.min(r.trim.end, length),
      }
    : { start: 0, end: length }
  // Until a handle moves, the trim is the saved one.
  const [draft, setDraft] = React.useState<Trim | null>(null)
  const trimTouched = draft !== null
  const trim = draft ?? saved
  const [profile, setProfile] = React.useState<ExportProfile>(defaultProfile)
  const [logOpen, setLogOpen] = React.useState(false)
  const [deleting, setDeleting] = React.useState(false)
  const stopAt = React.useRef<number | null>(null)
  // Bumped after a transcript edit, so the player loads the captions again.
  const [captionsVersion, setCaptionsVersion] = React.useState(0)
  // The app's address carries the files' versions; the counter covers a save
  // that lands within the same millisecond.
  const captions = r.media.captions
    ? withParam(
        withParam(
          r.media.captions,
          "media",
          source === "raw" ? "raw" : "final"
        ),
        "n",
        String(captionsVersion)
      )
    : null
  // Where playback was, so a new copy of the same video (the export replaced
  // after the subtitles went in) picks up there instead of at 0.
  const resume = React.useRef<Spot | null>(null)
  const transcribing = isTranscribing(r)
  // A transcript runs as the recording's job, after any export.
  const jobRunning =
    r.status === "processing" ||
    r.status === "uploading" ||
    r.status === "downloading"
  const progress =
    jobRunning || !transcribing ? r.progress : (r.transcript?.progress ?? 0)

  const trimDirty =
    trimTouched &&
    (Math.abs(trim.start - saved.start) > 0.05 ||
      Math.abs(trim.end - saved.end) > 0.05)
  // An unsaved trim: "Open MacRec" opens a new tab instead of replacing this one.
  useBusy(trimDirty)

  const seek = (t: number) => {
    const v = video.current
    if (v) v.currentTime = t
    setTime(t)
  }

  const onTrimChange = (t: Trim, moved: "start" | "end") => {
    setDraft(t)
    // The trim applies to the raw capture: preview that.
    if (source !== "raw" && r.media.raw) setSource("raw")
    else seek(t[moved])
  }

  const playSelection = () => {
    const v = video.current
    if (!v) return
    v.currentTime = trim.start
    stopAt.current = trim.end
    void v.play()
  }

  const saveTrim = async (exportToo: boolean) => {
    const value = toSave(trim, length)
    const v = await run(() => api.patchRecording(r.id, { trim: value }), {
      success: exportToo ? undefined : value ? "Trim saved" : "Trim cleared",
      error: "Could not save the trim",
    })
    if (!v) return
    put(v)
    setDraft(null)
    if (exportToo) await actions.process(v, { profile })
  }

  const links = (Object.entries(r.links) as [Destination, string][]).filter(
    ([, u]) => !!u
  )
  const canUploadTo = (["s3", "drive"] as Destination[]).filter(
    (d) => destinationsOn[d]
  )

  return (
    <>
      <div>
        <Link
          href="/"
          onClick={(e) => {
            if (!plainClick(e)) return
            e.preventDefault()
            goBack("/")
          }}
          className="inline-flex items-center gap-1 text-muted-foreground hover:text-foreground"
        >
          <ArrowLeftIcon className="size-4" />
          Library
        </Link>
      </div>
      <PageHeader
        stacked
        title={<TitleEdit recording={r} onSave={(t) => actions.rename(r, t)} />}
        summary={
          <span className="mt-1 flex flex-wrap items-center gap-x-2 gap-y-1">
            <StatusChip recording={r} />
            <Button
              variant="ghost"
              size="icon-xs"
              aria-pressed={r.starred}
              aria-label={r.starred ? "Remove the star" : "Star this recording"}
              onClick={() => actions.star(r)}
            >
              <StarIcon
                className={cn(r.starred && "fill-amber-400 text-amber-400")}
              />
            </Button>
            <span className="tabular-nums">
              {when(r.createdAt)} · {durationText(r.duration)}
              {r.sizeBytes ? ` · ${bytes(r.sizeBytes)}` : ""}
            </span>
          </span>
        }
        actions={
          <>
            {r.shareLink && (
              <Button variant="outline" onClick={() => actions.copyLink(r)}>
                <CopyIcon />
                Copy link
              </Button>
            )}
            {!r.cloudOnly && (
              <Button variant="outline" onClick={() => actions.reveal(r)}>
                <FolderOpenIcon />
                Show in Finder
              </Button>
            )}
            <DropdownMenu>
              <DropdownMenuTrigger asChild>
                <Button variant="outline" size="icon" aria-label="More actions">
                  <MoreHorizontalIcon />
                </Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent align="end">
                {r.cloudOnly && !busy && (
                  <DropdownMenuItem onSelect={() => actions.download(r)}>
                    <CloudDownloadIcon />
                    Download to this Mac
                  </DropdownMenuItem>
                )}
                {links.length > 0 && !r.cloudOnly && !busy && (
                  <DropdownMenuItem onSelect={() => actions.deleteCloud(r)}>
                    <CloudOffIcon />
                    Delete the uploaded copies
                  </DropdownMenuItem>
                )}
                {r.media.log && (
                  <DropdownMenuItem onSelect={() => setLogOpen(true)}>
                    <FileTextIcon />
                    Show the processing log
                  </DropdownMenuItem>
                )}
                <DropdownMenuSeparator />
                <DropdownMenuItem
                  variant="destructive"
                  onSelect={() => setDeleting(true)}
                >
                  <Trash2Icon />
                  Delete…
                </DropdownMenuItem>
              </DropdownMenuContent>
            </DropdownMenu>
          </>
        }
      />

      {r.status === "failed" && (
        <Alert variant="destructive" className="border-bad/30 bg-bad-soft">
          <CircleAlertIcon />
          <AlertTitle>The export failed</AlertTitle>
          <AlertDescription className="flex flex-col gap-3">
            <p>{plainError(r.error)}</p>
            <div className="flex flex-wrap gap-2">
              <Button size="sm" onClick={() => actions.process(r, { profile })}>
                <RotateCcwIcon />
                Retry
              </Button>
              <Button
                size="sm"
                variant="outline"
                onClick={() =>
                  actions.process(r, { profile, skipRnnoise: true })
                }
              >
                Retry without RNNoise
              </Button>
              {r.media.log && (
                <Button
                  size="sm"
                  variant="ghost"
                  onClick={() => setLogOpen(true)}
                >
                  <FileTextIcon />
                  Show log
                </Button>
              )}
            </div>
          </AlertDescription>
        </Alert>
      )}

      {busy && (
        <div
          className="flex items-center gap-4 rounded-xl border p-3"
          aria-live="polite"
        >
          <div className="min-w-0 flex-1">
            <div className="mb-1.5 flex justify-between text-sm">
              <span className="font-medium">
                {r.status === "processing"
                  ? "Exporting"
                  : r.status === "uploading"
                    ? "Uploading"
                    : r.status === "downloading"
                      ? "Downloading"
                      : r.transcript?.status === "downloading"
                        ? "Downloading the speech model"
                        : "Transcribing"}
              </span>
              <span className="text-muted-foreground tabular-nums">
                {Math.round(progress * 100)}%
              </span>
            </div>
            <Progress value={progress * 100} aria-label="Progress" />
          </div>
          <Button variant="outline" size="sm" onClick={() => actions.cancel(r)}>
            <XIcon />
            Cancel
          </Button>
        </div>
      )}

      <div className="flex flex-col gap-3">
        <div
          data-shared-media={r.id}
          className="media-ground relative mx-auto aspect-video w-full max-w-[calc(58svh*16/9)] overflow-hidden rounded-xl ring-1 ring-border"
        >
          {src ? (
            <VideoPlayer
              ref={video}
              key={src}
              src={src}
              preload="metadata"
              poster={r.media.thumb ?? undefined}
              hasCaptions={!!captions}
              onLoadedMetadata={(e) => {
                const d = e.currentTarget.duration
                if (Number.isFinite(d) && d > 0) setVideoDuration(d)
                const was = resume.current
                if (trimTouched) e.currentTarget.currentTime = trim.start
                else if (was && was.source === source && was.time > 0) {
                  e.currentTarget.currentTime = was.time
                  if (was.playing) void e.currentTarget.play()
                }
              }}
              onTimeUpdate={(e) => {
                const t = e.currentTarget.currentTime
                setTime(t)
                resume.current =
                  playbackSpot(e.currentTarget, source) ?? resume.current
                if (stopAt.current !== null && t >= stopAt.current) {
                  e.currentTarget.pause()
                  stopAt.current = null
                }
              }}
              onPause={(e) => {
                stopAt.current = null
                resume.current =
                  playbackSpot(e.currentTarget, source) ?? resume.current
              }}
            >
              {captions && (
                <track
                  key={captions}
                  kind="captions"
                  label={languageName(r.transcript?.languages[0])}
                  srcLang={r.transcript?.languages[0]?.split("-")[0] ?? "en"}
                  src={captions}
                />
              )}
            </VideoPlayer>
          ) : (
            <div className="flex size-full items-center justify-center text-white/60">
              Nothing to play on this Mac.
            </div>
          )}
        </div>
        {[r.media.final, r.media.raw].filter(Boolean).length > 1 && (
          <ToggleGroup
            type="single"
            variant="outline"
            size="sm"
            value={source}
            onValueChange={(v) => v && setSource(v as typeof source)}
            aria-label="Play"
          >
            <ToggleGroupItem value="final" className="px-3">
              Export
            </ToggleGroupItem>
            <ToggleGroupItem value="raw" className="px-3">
              Original capture
            </ToggleGroupItem>
          </ToggleGroup>
        )}
      </div>

      {r.hasRaw && (
        <section aria-label="Trim" className="flex flex-col gap-3">
          <div className="flex flex-wrap items-end justify-between gap-2">
            <div>
              <h2 className="section-title">Trim</h2>
              <p className="text-muted-foreground">
                Drag the handles to cut the start and end. The next export
                applies it.
              </p>
            </div>
            <div className="flex flex-wrap gap-2">
              <Button variant="ghost" size="sm" onClick={playSelection}>
                <PlayIcon />
                Play selection
              </Button>
              {!isWhole(trim, length) && (
                <Button
                  variant="ghost"
                  size="sm"
                  onClick={() => setDraft({ start: 0, end: length })}
                >
                  Keep all
                </Button>
              )}
            </div>
          </div>
          <TrimEditor
            duration={length}
            value={trim}
            onChange={onTrimChange}
            src={r.media.raw}
            currentTime={source === "raw" ? time : undefined}
            onSeek={(t) =>
              source === "raw" ? seek(t) : (setSource("raw"), seek(t))
            }
          />
          {trimDirty && (
            <div className="flex flex-wrap items-center justify-end gap-2">
              <Button variant="ghost" onClick={() => setDraft(null)}>
                Undo changes
              </Button>
              <Button
                variant="outline"
                onClick={() => saveTrim(false)}
                disabled={busy}
              >
                Save trim
              </Button>
              <Button onClick={() => saveTrim(true)} disabled={busy}>
                Save and export again
              </Button>
            </div>
          )}
        </section>
      )}

      <TranscriptPanel
        recording={r}
        source={source}
        time={time}
        onSeek={(t) => {
          seek(t)
          void video.current?.play()
        }}
        onSaved={() => setCaptionsVersion((n) => n + 1)}
        defaultLanguage={defaultLanguage}
      />

      <div className="grid gap-8 lg:grid-cols-2">
        <section aria-label="Export" className="flex flex-col gap-3">
          <div>
            <h2 className="section-title">Export</h2>
            <p className="text-muted-foreground">
              {r.hasFinal
                ? "Exported. Export again after changing the trim or the profile."
                : "Not exported yet."}
            </p>
          </div>
          <div className="flex flex-wrap items-center gap-2">
            <Select
              value={profile}
              onValueChange={(v) => setProfile(v as ExportProfile)}
            >
              <SelectTrigger className="w-72" aria-label="Export profile">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {profiles.map((p) => (
                  <SelectItem key={p.value} value={p.value}>
                    {p.label}{" "}
                    <span className="text-muted-foreground">
                      {p.description}
                    </span>
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            <Button
              variant={r.hasFinal ? "outline" : "default"}
              disabled={busy || !r.hasRaw}
              onClick={() => actions.process(r, { profile })}
            >
              <RefreshCwIcon />
              {r.hasFinal ? "Export again" : "Export"}
            </Button>
          </div>
          {!r.hasRaw && (
            <p className="text-xs text-muted-foreground">
              The raw capture is no longer on this Mac, so it can't be exported
              again.
            </p>
          )}
        </section>

        <section aria-label="Uploads" className="flex flex-col gap-3">
          <div className="flex items-end justify-between gap-2">
            <div>
              <h2 className="section-title">Uploads</h2>
              <p className="text-muted-foreground">
                {links.length
                  ? "Where it is, and its links."
                  : canUploadTo.length
                    ? "Not uploaded yet."
                    : "No destination is set up."}
              </p>
            </div>
            {canUploadTo.length > 0 && !r.cloudOnly && (
              <Button
                variant="outline"
                size="sm"
                disabled={busy || !r.hasFinal}
                onClick={() => actions.upload(r)}
              >
                <CloudUploadIcon />
                {links.length ? "Upload again" : "Upload"}
              </Button>
            )}
          </div>
          <ul className="flex flex-col divide-y border-y">
            {(["s3", "drive"] as Destination[])
              .filter((d) => r.links[d] || destinationsOn[d])
              .map((d) => (
                <DestinationRow
                  key={d}
                  dest={d}
                  link={r.links[d]}
                  isShare={r.shareLink === r.links[d]}
                  onUpload={
                    !r.cloudOnly && r.hasFinal && !busy
                      ? () => actions.upload(r, [d])
                      : undefined
                  }
                />
              ))}
            {canUploadTo.length === 0 && links.length === 0 && (
              <li className="py-3 text-muted-foreground">
                Set up S3 or Google Drive in{" "}
                <Link
                  href="/settings/uploads"
                  className="text-primary hover:underline"
                >
                  Settings › Uploads
                </Link>
                .
              </li>
            )}
          </ul>
        </section>
      </div>

      {r.note && (
        <section
          aria-label="Notes"
          className="flex gap-2 rounded-xl bg-muted/60 p-3"
        >
          <InfoIcon className="mt-0.5 size-4 shrink-0 text-muted-foreground" />
          <p>{r.note}</p>
        </section>
      )}

      <section
        aria-label="Details"
        className="flex flex-col gap-3 border-t pt-5"
      >
        <h2 className="section-title">Details</h2>
        <Facts
          items={[
            [
              "Recorded",
              new Date(r.createdAt).toLocaleString(undefined, {
                dateStyle: "medium",
                timeStyle: "short",
              }),
            ],
            ["Length", durationText(r.duration)],
            [
              "Trim",
              r.trim
                ? `${durationText(r.trim.start)} – ${durationText(r.trim.end)}`
                : "None",
            ],
            [
              "Audio",
              [r.hasMic && "Microphone", r.hasSystem && "System audio"]
                .filter(Boolean)
                .join(", ") || "None",
            ],
            [
              "On this Mac",
              r.cloudOnly
                ? "Nothing (in the cloud)"
                : [r.hasRaw && "Raw capture", r.hasFinal && "Export"]
                    .filter(Boolean)
                    .join(", ") +
                  (r.sizeBytes ? ` · ${bytes(r.sizeBytes)}` : ""),
            ],
          ]}
        />
      </section>

      <LogDialog
        url={r.media.log}
        title={r.title}
        open={logOpen}
        onOpenChange={setLogOpen}
      />
      <DeleteDialog
        recording={r}
        open={deleting}
        onOpenChange={setDeleting}
        onConfirm={async (cloud) => {
          setDeleting(false)
          if (await actions.remove(r, cloud)) navigate("/")
        }}
      />
    </>
  )
}

function DestinationRow({
  dest,
  link,
  isShare,
  onUpload,
}: {
  dest: Destination
  link?: string
  isShare: boolean
  onUpload?: () => void
}) {
  return (
    <li className="flex min-h-12 items-center gap-3 py-2">
      <div className="w-24 shrink-0 font-medium">{destinationName(dest)}</div>
      {link ? (
        <>
          <a
            href={link}
            target="_blank"
            rel="noreferrer"
            className="min-w-0 flex-1 truncate font-mono text-xs text-muted-foreground hover:text-foreground hover:underline"
            title={link}
          >
            {link}
          </a>
          {isShare && (
            <span className="hidden text-xs text-muted-foreground sm:inline">
              copied link
            </span>
          )}
          <Button
            variant="ghost"
            size="icon-sm"
            aria-label={`Copy the ${destinationName(dest)} link`}
            onClick={() =>
              run(() => navigator.clipboard.writeText(link), {
                success: "Link copied",
                error: "Could not copy the link",
              })
            }
          >
            <CopyIcon />
          </Button>
          <Button
            variant="ghost"
            size="icon-sm"
            aria-label={`Open the ${destinationName(dest)} link`}
            asChild
          >
            <a href={link} target="_blank" rel="noreferrer">
              <ExternalLinkIcon />
            </a>
          </Button>
        </>
      ) : (
        <>
          <span className="flex-1 text-muted-foreground">Not uploaded</span>
          {onUpload && (
            <Button variant="ghost" size="sm" onClick={onUpload}>
              Upload
            </Button>
          )}
        </>
      )}
    </li>
  )
}

// TitleEdit is the title, editable in place: Enter or leaving saves, Escape
// puts it back.
function TitleEdit({
  recording: r,
  onSave,
}: {
  recording: Recording
  onSave: (t: string) => void
}) {
  const [value, setValue] = React.useState(r.title)
  const [editing, setEditing] = React.useState(false)
  useBusy(editing && value !== r.title)
  const shown = editing ? value : r.title
  return (
    <input
      aria-label="Title"
      value={shown}
      onFocus={() => {
        setValue(r.title)
        setEditing(true)
      }}
      onChange={(e) => setValue(e.target.value)}
      onBlur={() => {
        setEditing(false)
        if (value.trim() && value.trim() !== r.title) onSave(value)
        else setValue(r.title)
      }}
      onKeyDown={(e) => {
        if (e.key === "Enter") {
          e.preventDefault()
          e.currentTarget.blur()
        }
        if (e.key === "Escape") {
          setValue(r.title)
          setEditing(false)
          requestAnimationFrame(() => (e.target as HTMLInputElement).blur())
        }
      }}
      className="-mx-1.5 w-[calc(100%+0.75rem)] min-w-0 truncate rounded-md bg-transparent px-1.5 outline-none hover:bg-muted focus:bg-muted focus-visible:ring-2 focus-visible:ring-ring/50"
    />
  )
}

// languageName: "en-US" → "English (United States)", in the browser's language.
function languageName(tag: string | undefined) {
  if (!tag) return "Captions"
  try {
    return (
      new Intl.DisplayNames([navigator.language], { type: "language" }).of(
        tag
      ) ?? tag
    )
  } catch {
    return tag
  }
}
