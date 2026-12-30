import * as React from "react"
import { toast } from "sonner"
import {
  BookOpenIcon,
  CheckCircle2Icon,
  CopyIcon,
  ExternalLinkIcon,
  FolderOpenIcon,
  LoaderCircleIcon,
  MicIcon,
  MicOffIcon,
  ShieldAlertIcon,
  ShieldCheckIcon,
  XCircleIcon,
} from "lucide-react"

import { MicMeter } from "@/components/mic-meter"
import { PageHeader, Row, Section } from "@/components/page"
import {
  FixButton,
  PermissionState,
  permissionText,
} from "@/components/permission-row"
import { ShortcutInput } from "@/components/shortcut-input"
import { FreeUpSpace } from "@/components/free-up-space"
import { StorageSummary } from "@/components/storage-summary"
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
import { Input } from "@/components/ui/input"
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select"
import { Skeleton } from "@/components/ui/skeleton"
import { Slider } from "@/components/ui/slider"
import { Switch } from "@/components/ui/switch"
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group"
import {
  api,
  type Agents,
  type Destination,
  type PermissionKind,
  type Settings,
} from "@/lib/api"
import { run } from "@/lib/actions"
import { when } from "@/lib/format"
import {
  afterUploads,
  captureModes,
  codecs,
  outputScales,
  profiles,
} from "@/lib/options"
import { Link, settingsSections, type SettingsSection } from "@/lib/router"
import { useFetch } from "@/lib/use-fetch"
import { useLive, useMicPreview } from "@/lib/use-live"
import { useSettings } from "@/lib/use-settings"
import { cn } from "@/lib/utils"

export const sectionTitle: Record<SettingsSection, string> = {
  recording: "Recording",
  audio: "Audio",
  "auto-zoom": "Auto-zoom",
  export: "Export",
  transcripts: "Transcripts",
  uploads: "Uploads",
  shortcuts: "Shortcuts",
  agents: "AI agents",
  storage: "Storage",
  about: "About",
}

const sectionSummary: Record<SettingsSection, string> = {
  recording: "What gets captured, and how.",
  audio: "Which sounds are recorded, and how they are cleaned up.",
  "auto-zoom": "Zoom in on clicks, the way a viewer would look.",
  export: "The video file MacRec makes after recording.",
  transcripts: "What was said, as text and captions. Made on this Mac.",
  uploads: "Where recordings go, and the link you get.",
  shortcuts: "Keys that work in every app.",
  agents:
    "Let AI agents and the macrec command record, with your OK each time.",
  storage: "Where recordings are kept, and how much room they take.",
  about: "This copy of MacRec, and what it may use.",
}

export function SettingsPage({ section }: { section: SettingsSection }) {
  const { settings, patch } = useSettings()
  const nav = React.useRef<HTMLElement>(null)
  React.useEffect(() => {
    nav.current
      ?.querySelector('[aria-current="page"]')
      ?.scrollIntoView({ block: "nearest", inline: "center" })
  }, [section])
  return (
    <div className="mx-auto flex w-full max-w-3xl flex-col gap-6">
      <nav
        ref={nav}
        aria-label="Settings sections"
        className="flex max-w-full gap-0.5 self-center overflow-x-auto rounded-full p-0.5 well"
      >
        {settingsSections.map((s) => (
          <Link
            key={s}
            href={`/settings/${s}`}
            aria-current={s === section ? "page" : undefined}
            className={cn(
              "shrink-0 rounded-full px-3 py-1 text-sm whitespace-nowrap",
              s === section
                ? "bg-card font-medium shadow-sm dark:bg-white/10 dark:shadow-[inset_0_1px_0_rgb(255_255_255/0.1),0_1px_3px_rgb(0_0_0/0.6)]"
                : "text-muted-foreground hover:text-foreground"
            )}
          >
            {sectionTitle[s]}
          </Link>
        ))}
      </nav>
      <PageHeader
        title={sectionTitle[section]}
        summary={sectionSummary[section]}
      />
      {section === "about" ? (
        <AboutSection />
      ) : !settings ? (
        <div className="flex flex-col gap-3">
          {Array.from({ length: 5 }, (_, i) => (
            <Skeleton key={i} className="h-12" />
          ))}
        </div>
      ) : (
        <div className="flex flex-col gap-8">
          {section === "recording" && (
            <RecordingSection s={settings} patch={patch} />
          )}
          {section === "audio" && <AudioSection s={settings} patch={patch} />}
          {section === "auto-zoom" && (
            <ZoomSection s={settings} patch={patch} />
          )}
          {section === "export" && <ExportSection s={settings} patch={patch} />}
          {section === "transcripts" && (
            <TranscriptsSection s={settings} patch={patch} />
          )}
          {section === "uploads" && (
            <UploadsSection s={settings} patch={patch} />
          )}
          {section === "shortcuts" && (
            <ShortcutsSection s={settings} patch={patch} />
          )}
          {section === "agents" && <AgentsSection s={settings} patch={patch} />}
          {section === "storage" && (
            <StorageSection s={settings} patch={patch} />
          )}
        </div>
      )}
    </div>
  )
}

type P = { s: Settings; patch: ReturnType<typeof useSettings>["patch"] }

function Toggle({
  s,
  patch,
  k,
  label,
  description,
  disabled,
}: P & {
  k: {
    [K in keyof Settings]: Settings[K] extends boolean ? K : never
  }[keyof Settings]
  label: string
  description?: React.ReactNode
  disabled?: boolean
}) {
  const id = `set-${k}`
  return (
    <Row
      label={label}
      description={description}
      htmlFor={id}
      disabled={disabled}
    >
      <Switch
        id={id}
        checked={s[k] as boolean}
        disabled={disabled}
        onCheckedChange={(v) => patch({ [k]: v })}
      />
    </Row>
  )
}

function Choice<T extends string>({
  value,
  options,
  onChange,
  label,
  className,
}: {
  value: T
  options: { value: T; label: string }[]
  onChange: (v: T) => void
  label: string
  className?: string
}) {
  return (
    <Select value={value} onValueChange={(v) => onChange(v as T)}>
      <SelectTrigger aria-label={label} className={cn("w-56", className)}>
        <SelectValue />
      </SelectTrigger>
      <SelectContent>
        {options.map((o) => (
          <SelectItem key={o.value} value={o.value}>
            {o.label}
          </SelectItem>
        ))}
      </SelectContent>
    </Select>
  )
}

// TextSetting saves when the field is left or Enter is pressed.
function TextSetting({
  value,
  onSave,
  label,
  placeholder,
  type = "text",
  className,
  mono,
}: {
  value: string
  onSave: (v: string) => void
  label: string
  placeholder?: string
  type?: string
  className?: string
  mono?: boolean
}) {
  const [v, setV] = React.useState(value)
  const [was, setWas] = React.useState(value)
  if (value !== was) {
    setWas(value)
    setV(value)
  }
  return (
    <Input
      aria-label={label}
      value={v}
      type={type}
      placeholder={placeholder}
      spellCheck={false}
      autoComplete="off"
      onChange={(e) => setV(e.target.value)}
      onBlur={() => v !== value && onSave(v)}
      onKeyDown={(e) => {
        if (e.key === "Enter") e.currentTarget.blur()
        if (e.key === "Escape") setV(value)
      }}
      className={cn("w-72 max-w-full", mono && "font-mono text-xs", className)}
    />
  )
}

// ---- Recording

function RecordingSection({ s, patch }: P) {
  const { permissions } = useLive()
  return (
    <>
      <Section title="Capture">
        <Row
          label="Record"
          description="What New recording captures. The menu bar can pick each time."
        >
          <Choice
            label="Record"
            value={s.captureMode}
            options={captureModes}
            onChange={(v) => patch({ captureMode: v })}
          />
        </Row>
        <Row label="Frame rate">
          <ToggleGroup
            type="single"
            variant="outline"
            value={String(s.fps)}
            onValueChange={(v) => v && patch({ fps: Number(v) as 30 | 60 })}
            aria-label="Frame rate"
          >
            <ToggleGroupItem value="30" className="px-3">
              30 fps
            </ToggleGroupItem>
            <ToggleGroupItem value="60" className="px-3">
              60 fps
            </ToggleGroupItem>
          </ToggleGroup>
        </Row>
        <Row
          label="Codec"
          description="HEVC files are about half the size; H.264 plays on older devices."
        >
          <Choice
            label="Codec"
            value={s.codec}
            options={codecs}
            onChange={(v) => patch({ codec: v })}
          />
        </Row>
        <Row
          label="Resolution"
          description="A smaller size records faster and makes smaller files."
        >
          <Choice
            label="Resolution"
            value={s.outputScale}
            options={outputScales}
            onChange={(v) => patch({ outputScale: v })}
          />
        </Row>
        <Row label="Countdown" description="Seconds before recording starts.">
          <Choice
            label="Countdown"
            className="w-32"
            value={String(s.countdown)}
            options={Array.from({ length: 11 }, (_, i) => ({
              value: String(i),
              label: i === 0 ? "None" : `${i} s`,
            }))}
            onChange={(v) => patch({ countdown: Number(v) })}
          />
        </Row>
      </Section>
      <Section title="On screen">
        <Toggle s={s} patch={patch} k="showCursor" label="Show the pointer" />
        <Toggle
          s={s}
          patch={patch}
          k="clickHighlight"
          label="Highlight clicks"
          description="A ripple where you click."
        />
        <Toggle
          s={s}
          patch={patch}
          k="cameraBubble"
          label="Camera bubble"
          description={
            permissions?.camera !== "granted" && s.cameraBubble ? (
              <span className="text-warn-text">
                MacRec may not use the camera yet: allow it in About.
              </span>
            ) : (
              "Your face in a round corner of the recording."
            )
          }
        />
      </Section>
      <Section title="App">
        <Toggle
          s={s}
          patch={patch}
          k="launchAtLogin"
          label="Open MacRec at login"
          description="So the shortcut always works."
        />
        <Toggle
          s={s}
          patch={patch}
          k="notifyWhenDone"
          label="Notify me when a recording is ready or uploaded"
        />
      </Section>
    </>
  )
}

// ---- Audio

function AudioSection({ s, patch }: P) {
  const sources = useFetch(() => api.sources())
  const [testing, setTesting] = React.useState(false)
  // Turning the mic off (here or from the menu bar) ends a test, so the mic
  // isn't left open with a disabled Stop button.
  const [micWasOn, setMicWasOn] = React.useState(s.recordMic)
  if (s.recordMic !== micWasOn) {
    setMicWasOn(s.recordMic)
    if (!s.recordMic) setTesting(false)
  }
  const level = useMicPreview(testing && s.recordMic)
  const mics = sources.data?.mics ?? []
  return (
    <>
      <Section title="Sources">
        <Toggle
          s={s}
          patch={patch}
          k="recordSystemAudio"
          label="System audio"
          description="What your Mac plays: calls, videos, alerts."
        />
        <Toggle s={s} patch={patch} k="recordMic" label="Microphone" />
        <Row label="Microphone device" disabled={!s.recordMic}>
          <Select
            value={s.micDeviceId ?? "default"}
            onValueChange={(v) =>
              patch({ micDeviceId: v === "default" ? null : v })
            }
            disabled={!s.recordMic}
          >
            <SelectTrigger
              aria-label="Microphone device"
              className="w-72 max-w-full"
            >
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="default">
                System default
                {mics.find((m) => m.isDefault)
                  ? ` (${mics.find((m) => m.isDefault)!.name})`
                  : ""}
              </SelectItem>
              {mics.map((m) => (
                <SelectItem key={m.id} value={m.id}>
                  {m.name}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </Row>
        <Row
          label="Level"
          description={
            testing
              ? "Say something: the bars should reach the middle."
              : "Listens while on. Nothing is recorded."
          }
          disabled={!s.recordMic}
        >
          <MicMeter
            level={level}
            bars={20}
            className={cn(!testing && "opacity-40")}
          />
          <Button
            variant="outline"
            size="sm"
            onClick={() => setTesting((t) => !t)}
            disabled={!s.recordMic}
            aria-pressed={testing}
          >
            {testing ? <MicOffIcon /> : <MicIcon />}
            {testing ? "Stop" : "Test"}
          </Button>
        </Row>
      </Section>
      <Section title="While recording">
        <Toggle
          s={s}
          patch={patch}
          k="liveCleanMic"
          label="Also save a live-cleaned mic track"
          description="An extra track in the raw capture."
        />
      </Section>
      <Section
        title="Cleanup"
        description="Applied when the recording is exported."
      >
        <Toggle
          s={s}
          patch={patch}
          k="echoCancel"
          label="Remove speaker echo"
          description="For calls without headphones: takes the other side's voice out of your mic."
        />
        <Toggle
          s={s}
          patch={patch}
          k="cleanAudio"
          label="Clean up my voice"
          description="Removes noise, evens out the level, and adds clarity."
        />
        <Toggle
          s={s}
          patch={patch}
          k="rnnoiseEnabled"
          label="RNNoise (experimental)"
          description="A stronger noise filter. It can fail on some recordings; MacRec then exports again without it."
        />
        {s.rnnoiseEnabled && (
          <Row
            label="RNNoise model"
            description="A .rnnn file. Empty uses the model that comes with MacRec."
          >
            <TextSetting
              label="RNNoise model"
              value={s.rnnoiseModelPath}
              placeholder="Bundled model"
              mono
              onSave={(v) => patch({ rnnoiseModelPath: v })}
            />
          </Row>
        )}
        <Toggle
          s={s}
          patch={patch}
          k="normalizeLoudness"
          label="Even loudness"
          description="To −16 LUFS, like most podcasts."
        />
        <Toggle
          s={s}
          patch={patch}
          k="trimSilence"
          label="Trim long silences"
          description="Cuts pauses over 1.5 s from the video and the sound together."
        />
        <Toggle
          s={s}
          patch={patch}
          k="mixToSingleTrack"
          label="Mix into one track"
          description="Off exports your voice and the system audio as two tracks."
        />
      </Section>
    </>
  )
}

// ---- Auto-zoom

function ZoomSection({ s, patch }: P) {
  const [level, setLevel] = React.useState(s.zoomLevel)
  const [was, setWas] = React.useState(s.zoomLevel)
  if (s.zoomLevel !== was) {
    setWas(s.zoomLevel)
    setLevel(s.zoomLevel)
  }
  return (
    <Section title="Auto-zoom">
      <Toggle
        s={s}
        patch={patch}
        k="autoZoom"
        label="Zoom into clicks"
        description="Smoothly, following the pointer."
      />
      <Row
        label="Zoom level"
        description="How close it gets."
        disabled={!s.autoZoom}
      >
        <Slider
          className="w-48"
          min={1.2}
          max={3}
          step={0.1}
          value={[level]}
          disabled={!s.autoZoom}
          onValueChange={([v]) => setLevel(Math.round(v * 10) / 10)}
          onValueCommit={([v]) => patch({ zoomLevel: Math.round(v * 10) / 10 })}
          aria-label="Zoom level"
        />
        <span className="w-10 text-right tabular-nums">
          {level.toFixed(1)}×
        </span>
      </Row>
      <Toggle
        s={s}
        patch={patch}
        k="zoomOnlyBursts"
        label="Only on bursts of clicks"
        description="Two or more clicks within 2 seconds."
        disabled={!s.autoZoom}
      />
    </Section>
  )
}

// ---- Export

function ExportSection({ s, patch }: P) {
  return (
    <>
      <Section title="After recording">
        <Toggle
          s={s}
          patch={patch}
          k="autoProcess"
          label="Export automatically"
          description="Right after you stop. Off leaves it for later."
        />
        <Toggle
          s={s}
          patch={patch}
          k="liveExport"
          label="Export while recording"
          description={
            s.autoZoom
              ? "Encodes the video as you record, when the Mac has room for it, so the export after you stop takes seconds. Not used yet with auto-zoom on."
              : "Encodes the video as you record, when the Mac has room for it, so the export after you stop takes seconds."
          }
          disabled={!s.autoProcess}
        />
        <Toggle
          s={s}
          patch={patch}
          k="liveExportOnlyOnPower"
          label="Only on power"
          description="Wait while the Mac runs on battery."
          disabled={!s.autoProcess || !s.liveExport}
        />
        <Toggle
          s={s}
          patch={patch}
          k="hardwareEncode"
          label="Encode with the media engine"
          description="Share and Web only. Uses about a third of the CPU, but the files come out several times larger. Archive always uses x265."
        />
      </Section>
      <section aria-label="Default profile" className="flex flex-col gap-3">
        <div>
          <h2 className="section-title">Default profile</h2>
          <p className="text-muted-foreground">
            Any recording can be exported again with another.
          </p>
        </div>
        <div
          role="radiogroup"
          aria-label="Default profile"
          className="grid gap-3 sm:grid-cols-3"
        >
          {profiles.map((p) => {
            const on = s.exportProfile === p.value
            return (
              <button
                key={p.value}
                type="button"
                role="radio"
                aria-checked={on}
                onClick={() => patch({ exportProfile: p.value })}
                className={cn(
                  "flex flex-col items-start gap-1 rounded-xl border p-4 text-left outline-none focus-visible:ring-3 focus-visible:ring-ring/50",
                  on ? "border-primary bg-primary/5" : "hover:bg-muted/60"
                )}
              >
                <span className="flex w-full items-center justify-between font-medium">
                  {p.label}
                  <span
                    className={cn(
                      "size-4 rounded-full border",
                      on ? "border-[5px] border-primary" : "border-input"
                    )}
                  />
                </span>
                <span className="text-muted-foreground">{p.description}</span>
              </button>
            )
          })}
        </div>
      </section>
    </>
  )
}

// ---- Transcripts

function TranscriptsSection({ s, patch }: P) {
  const { data: engine, error } = useFetch(() => api.transcription(), [])
  if (error)
    return <p className="text-bad-text">Couldn't ask the app: {error}</p>
  if (!engine)
    return (
      <div className="flex flex-col gap-3">
        <Skeleton className="h-12" />
        <Skeleton className="h-12" />
      </div>
    )
  if (!engine.available)
    return (
      <Section title="Not on this Mac">
        <p className="py-3 text-muted-foreground">
          {engine.reason ?? "Transcripts aren't available on this Mac."}{" "}
          Everything else in MacRec works as before.
        </p>
      </Section>
    )
  const auto = engine.languages.find((l) => l.id === engine.automatic)
  const chosen = engine.languages.find((l) => l.id === s.transcribeLanguage)
  const model = chosen ?? auto
  return (
    <>
      <Section title="After recording">
        <Toggle
          s={s}
          patch={patch}
          k="transcribe"
          label="Transcribe new recordings"
          description="After the export. Adds captions to the video and makes recordings searchable by what was said."
        />
        <Row
          label="Language"
          description={
            model
              ? model.installed
                ? "Its speech model is on this Mac."
                : "macOS downloads its speech model the first time."
              : "Apple's speech engine doesn't know this language."
          }
          disabled={!s.transcribe && !s.liveCaptions}
        >
          <Select
            value={s.transcribeLanguage ?? "auto"}
            onValueChange={(v) =>
              patch({ transcribeLanguage: v === "auto" ? null : v })
            }
            disabled={!s.transcribe && !s.liveCaptions}
          >
            <SelectTrigger aria-label="Language" className="w-64">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="auto">
                Automatic{auto ? ` (${auto.name})` : ""}
              </SelectItem>
              {engine.languages.map((l) => (
                <SelectItem key={l.id} value={l.id}>
                  {l.name}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </Row>
        <Row
          label="Transcribe"
          description="Your voice is the microphone; others are the system audio, as in a call."
          disabled={!s.transcribe && !s.liveCaptions}
        >
          <Choice
            label="Transcribe"
            value={s.transcribeTracks}
            onChange={(v) => patch({ transcribeTracks: v })}
            options={[
              { value: "both", label: "Your voice and others" },
              { value: "voice", label: "Only your voice" },
              { value: "system", label: "Only the system audio" },
            ]}
          />
        </Row>
      </Section>
      <Section title="While recording">
        <Toggle
          s={s}
          patch={patch}
          k="liveCaptions"
          label="Live captions"
          description="Shows what's said in the recording controls, as it's said. They're never in the video. Uses the language and tracks above; also in the menu and the controls, during a recording too."
        />
      </Section>
      <Section title="Privacy">
        <p className="py-3 text-muted-foreground">
          Transcripts are made by Apple's speech engine on this Mac. Nothing is
          sent anywhere. They're kept next to the recording, as{" "}
          <code className="font-mono text-xs">transcript.json</code> and caption
          files, and go up with it when it's uploaded.
        </p>
      </Section>
    </>
  )
}

// ---- Uploads

function TestButton({
  dest,
  disabled,
}: {
  dest: Destination
  disabled?: boolean
}) {
  const [state, setState] = React.useState<{
    busy?: boolean
    ok?: boolean
    message?: string
  }>({})
  return (
    <div className="flex flex-wrap items-center gap-3">
      <Button
        variant="outline"
        size="sm"
        aria-label={`Test ${dest === "s3" ? "S3" : "Google Drive"}`}
        disabled={disabled || state.busy}
        onClick={async () => {
          setState({ busy: true })
          const v = await run(() => api.test(dest), {
            error: "The test did not run",
          })
          setState(v ? { ok: v.ok, message: v.message } : {})
        }}
      >
        {state.busy && <LoaderCircleIcon className="animate-spin" />}
        Test
      </Button>
      {state.message && (
        <span
          role="status"
          className={cn(
            "inline-flex items-center gap-1.5",
            state.ok ? "text-ok-text" : "text-bad-text"
          )}
        >
          {state.ok ? (
            <CheckCircle2Icon className="size-4" />
          ) : (
            <XCircleIcon className="size-4" />
          )}
          {state.message}
        </span>
      )}
    </div>
  )
}

function SecretSetting({
  isSet,
  label,
  onSave,
}: {
  isSet: boolean
  label: string
  // Resolves true when the app saved it.
  onSave: (v: string) => Promise<boolean>
}) {
  const [v, setV] = React.useState("")
  const [confirmRemove, setConfirmRemove] = React.useState(false)
  const [editing, setEditing] = React.useState(!isSet)
  const [was, setWas] = React.useState(isSet)
  if (isSet !== was) {
    setWas(isSet)
    setEditing(!isSet)
  }
  if (!editing)
    return (
      <>
        <span className="inline-flex items-center gap-1.5 text-ok-text">
          <CheckCircle2Icon className="size-4" />
          Saved in the Keychain
        </span>
        <Button variant="ghost" size="sm" onClick={() => setEditing(true)}>
          Replace
        </Button>
        <Button
          variant="ghost"
          size="sm"
          onClick={() => setConfirmRemove(true)}
        >
          Remove
        </Button>
        <AlertDialog open={confirmRemove} onOpenChange={setConfirmRemove}>
          <AlertDialogContent>
            <AlertDialogHeader>
              <AlertDialogTitle>Remove this secret?</AlertDialogTitle>
              <AlertDialogDescription>
                “{label}” is deleted from the Keychain. Uploads to this
                destination stop working until you enter it again.
              </AlertDialogDescription>
            </AlertDialogHeader>
            <AlertDialogFooter>
              <AlertDialogCancel>Keep it</AlertDialogCancel>
              <AlertDialogAction
                variant="destructive"
                onClick={() => void onSave("")}
              >
                Remove
              </AlertDialogAction>
            </AlertDialogFooter>
          </AlertDialogContent>
        </AlertDialog>
      </>
    )
  return (
    <form
      className="flex gap-2"
      onSubmit={async (e) => {
        e.preventDefault()
        if (!v) return
        // Keep what was typed if the app refused it, so it can be retried.
        if (await onSave(v)) setV("")
      }}
    >
      <Input
        type="password"
        aria-label={label}
        value={v}
        onChange={(e) => setV(e.target.value)}
        placeholder={isSet ? "New secret" : "Not set"}
        autoComplete="off"
        className="w-56"
      />
      <Button type="submit" variant="outline" disabled={!v}>
        Save
      </Button>
      {isSet && (
        <Button type="button" variant="ghost" onClick={() => setEditing(false)}>
          Cancel
        </Button>
      )}
    </form>
  )
}

function UploadsSection({ s, patch }: P) {
  const { putSettings, settings } = useLive()
  const both = s.uploadS3 && s.uploadDrive
  const setSecret = async (
    fn: () => Promise<Record<string, boolean>>,
    ok: string
  ) => {
    const v = await run(fn, { success: ok, error: "Could not save the secret" })
    if (v && settings)
      putSettings({ ...settings, secrets: { ...settings.secrets, ...v } })
    return !!v
  }
  return (
    <>
      <Section
        title="S3-compatible storage"
        description="AWS S3, Cloudflare R2, Backblaze B2, MinIO, Wasabi."
      >
        <Toggle s={s} patch={patch} k="uploadS3" label="Upload to S3" />
        {s.uploadS3 && (
          <>
            <Row label="Endpoint" description="Empty for AWS.">
              <TextSetting
                label="Endpoint"
                value={s.s3Endpoint}
                placeholder="https://<account>.r2.cloudflarestorage.com"
                mono
                onSave={(v) => patch({ s3Endpoint: v })}
              />
            </Row>
            <Row label="Region">
              <TextSetting
                label="Region"
                value={s.s3Region}
                placeholder="us-east-1 (R2: auto)"
                onSave={(v) => patch({ s3Region: v })}
              />
            </Row>
            <Row label="Bucket">
              <TextSetting
                label="Bucket"
                value={s.s3Bucket}
                onSave={(v) => patch({ s3Bucket: v })}
              />
            </Row>
            <Row label="Key prefix" description="A folder inside the bucket.">
              <TextSetting
                label="Key prefix"
                value={s.s3Prefix}
                placeholder="macrec/"
                mono
                onSave={(v) => patch({ s3Prefix: v })}
              />
            </Row>
            <Row label="Access key ID">
              <TextSetting
                label="Access key ID"
                value={s.s3AccessKey}
                mono
                onSave={(v) => patch({ s3AccessKey: v })}
              />
            </Row>
            <Row
              label="Secret access key"
              description="Kept in the Keychain; never shown again."
            >
              <SecretSetting
                label="Secret access key"
                isSet={s.secrets.s3Secret}
                onSave={(v) =>
                  setSecret(
                    () => api.setS3Secret(v),
                    v ? "Secret saved" : "Secret removed"
                  )
                }
              />
            </Row>
            <Toggle
              s={s}
              patch={patch}
              k="s3PathStyle"
              label="Path-style addresses"
              description="For MinIO and some other servers."
            />
            <Row
              label="Public address"
              description="Links use it instead of signed links, if set."
            >
              <TextSetting
                label="Public address"
                value={s.s3PublicBase}
                placeholder="https://cdn.example.com"
                mono
                onSave={(v) => patch({ s3PublicBase: v })}
              />
            </Row>
            <Row label="Signed links last" disabled={!!s.s3PublicBase}>
              <Choice
                label="Signed links last"
                className="w-32"
                value={String(s.s3PresignHours)}
                options={[1, 6, 12, 24, 48, 72, 168].map((h) => ({
                  value: String(h),
                  label:
                    h === 168
                      ? "7 days"
                      : h >= 24
                        ? `${h / 24} day${h > 24 ? "s" : ""}`
                        : `${h} h`,
                }))}
                onChange={(v) => patch({ s3PresignHours: Number(v) })}
              />
            </Row>
            <Row
              label="Check the connection"
              description="Lists the bucket, to check the address, the keys and the bucket name. It writes nothing."
            >
              <TestButton dest="s3" />
            </Row>
          </>
        )}
      </Section>

      <Section title="Google Drive">
        <Toggle
          s={s}
          patch={patch}
          k="uploadDrive"
          label="Upload to Google Drive"
        />
        {s.uploadDrive && (
          <>
            <Row
              label="OAuth client ID"
              description="A Desktop app client in Google Cloud Console, with the Drive API on."
            >
              <TextSetting
                label="OAuth client ID"
                value={s.driveClientId}
                mono
                onSave={(v) => patch({ driveClientId: v })}
              />
            </Row>
            <Row label="OAuth client secret">
              <SecretSetting
                label="OAuth client secret"
                isSet={s.secrets.driveClientSecret}
                onSave={(v) =>
                  setSecret(
                    () => api.setDriveSecret(v),
                    v ? "Secret saved" : "Secret removed"
                  )
                }
              />
            </Row>
            <Row label="Folder ID" description="Empty puts files in My Drive.">
              <TextSetting
                label="Folder ID"
                value={s.driveFolderId}
                placeholder="My Drive"
                mono
                onSave={(v) => patch({ driveFolderId: v })}
              />
            </Row>
            <Toggle
              s={s}
              patch={patch}
              k="driveShareAnyone"
              label="Anyone with the link can watch"
            />
            <Row
              label="Account"
              description="MacRec can only see the files it uploads."
            >
              {s.secrets.driveConnected ? (
                <>
                  <span className="inline-flex items-center gap-1.5 text-ok-text">
                    <CheckCircle2Icon className="size-4" />
                    Signed in
                  </span>
                  <Button
                    variant="ghost"
                    size="sm"
                    onClick={async () => {
                      const v = await run(() => api.driveDisconnect(), {
                        success: "Signed out of Google Drive",
                        error: "Could not sign out",
                      })
                      if (v) putSettings(v)
                    }}
                  >
                    Sign out
                  </Button>
                </>
              ) : (
                <Button
                  size="sm"
                  disabled={!s.driveClientId || !s.secrets.driveClientSecret}
                  onClick={() =>
                    run(() => api.driveConnect(), {
                      success: () => ({
                        title: "Continue in the browser",
                        description:
                          "Sign in with Google in the tab that opened.",
                      }),
                      error: "Could not start the sign-in",
                    })
                  }
                >
                  Sign in with Google
                </Button>
              )}
            </Row>
            <Row label="Check the connection">
              <TestButton dest="drive" disabled={!s.secrets.driveConnected} />
            </Row>
          </>
        )}
      </Section>

      <Section title="After export">
        <Toggle
          s={s}
          patch={patch}
          k="autoUpload"
          label="Upload automatically"
          disabled={!s.uploadS3 && !s.uploadDrive}
        />
        <Toggle
          s={s}
          patch={patch}
          k="copyLinkOnUpload"
          label="Copy the link when the upload is done"
        />
        {both && (
          <Row label="Link to copy">
            <ToggleGroup
              type="single"
              variant="outline"
              // No choice saved: the app copies the first destination, which is
              // Drive when both are on (AppSettings.linkToCopy).
              value={s.copyLinkFrom ?? "drive"}
              onValueChange={(v) =>
                v && patch({ copyLinkFrom: v as Destination })
              }
              aria-label="Link to copy"
            >
              <ToggleGroupItem value="s3" className="px-3">
                S3
              </ToggleGroupItem>
              <ToggleGroupItem value="drive" className="px-3">
                Google Drive
              </ToggleGroupItem>
            </ToggleGroup>
          </Row>
        )}
      </Section>

      <section aria-label="After upload" className="flex flex-col gap-3">
        <div>
          <h2 className="section-title">After every destination has it</h2>
          <p className="text-muted-foreground">
            What happens to the files on this Mac.
          </p>
        </div>
        <div
          role="radiogroup"
          aria-label="After upload"
          className="flex flex-col divide-y border-y"
        >
          {afterUploads.map((o) => {
            const on = s.afterUpload === o.value
            return (
              <button
                key={o.value}
                type="button"
                role="radio"
                aria-checked={on}
                onClick={() => patch({ afterUpload: o.value })}
                className="flex items-start gap-3 py-3 text-left outline-none focus-visible:bg-muted"
              >
                <span
                  className={cn(
                    "mt-0.5 size-4 shrink-0 rounded-full border",
                    on ? "border-[5px] border-primary" : "border-input"
                  )}
                />
                <span>
                  <span className="font-medium">{o.label}</span>
                  <span className="block text-muted-foreground">
                    {o.description}
                  </span>
                </span>
              </button>
            )
          })}
        </div>
      </section>
    </>
  )
}

// ---- Shortcuts

function ShortcutsSection({ s, patch }: P) {
  return (
    <Section
      title="Global shortcuts"
      description="Click one, then press the new keys. Escape keeps the old one."
    >
      <Row label="Start or stop recording">
        <ShortcutInput
          label="Start or stop recording"
          value={s.shortcutRecord}
          onChange={(v) =>
            patch({ shortcutRecord: v }, { success: "Shortcut changed" })
          }
        />
      </Row>
      <Row label="Pause or resume">
        <ShortcutInput
          label="Pause or resume"
          value={s.shortcutPause}
          onChange={(v) =>
            patch({ shortcutPause: v }, { success: "Shortcut changed" })
          }
        />
      </Row>
    </Section>
  )
}

// ---- AI agents

function CopyLine({ label, text }: { label: string; text: string }) {
  return (
    <div className="flex w-full min-w-0 items-center gap-2">
      <code className="min-w-0 flex-1 truncate rounded-md px-2 py-1.5 font-mono text-xs well">
        {text}
      </code>
      <Button
        variant="outline"
        size="sm"
        aria-label={`Copy ${label}`}
        onClick={() =>
          void navigator.clipboard
            .writeText(text)
            .then(() => toast.success("Copied"))
            .catch(() => toast.error("Couldn't copy"))
        }
      >
        <CopyIcon />
        Copy
      </Button>
    </div>
  )
}

function CommandBlock({
  label,
  description,
  text,
}: {
  label: string
  description: string
  text: string
}) {
  return (
    <div className="flex flex-col gap-2 py-3">
      <div>
        <div className="font-medium">{label}</div>
        <p className="text-sm text-muted-foreground">{description}</p>
      </div>
      <CopyLine label={label} text={text} />
    </div>
  )
}

function useAgents() {
  const { data, error, reload } = useFetch(api.agents)
  const [live, setLive] = React.useState<Agents>()
  React.useEffect(() => {
    const on = (e: Event) => setLive((e as CustomEvent<Agents>).detail)
    window.addEventListener("macrec:agents", on)
    return () => window.removeEventListener("macrec:agents", on)
  }, [])
  return { agents: live ?? data, error, reload, setLive }
}

function AgentsSection({ s, patch }: P) {
  const { agents, error, setLive } = useAgents()
  const link = agents
    ? `sudo ln -sf "${agents.executable}" /usr/local/bin/macrec`
    : ""
  return (
    <>
      <Section title="Access">
        <Toggle
          s={s}
          patch={patch}
          k="agentsEnabled"
          label="Let agents ask to record"
          description="AI agents (over MCP) and the macrec command can ask to record the screen or upload one of their recordings. Each request opens an overlay on this Mac that names who is asking and what they want; only a click with your own mouse or trackpad allows it. Agents only ever see the recordings they made."
        />
      </Section>
      <Section
        title="Add MacRec to an agent"
        description="MacRec runs as an MCP server over stdio."
      >
        {!agents ? (
          <Skeleton className="h-12" />
        ) : (
          <>
            <CommandBlock
              label="Every agent on this Mac"
              description="Adds MacRec to Claude Code, Claude Desktop and Cursor, whichever are installed. Needs the macrec command (below)."
              text="macrec setup"
            />
            <CommandBlock
              label="Claude Code"
              description="Or add it by hand. Run this once in a terminal."
              text={agents.command}
            />
            <CommandBlock
              label="Other MCP clients"
              description="The command to run, with the argument --mcp."
              text={`${agents.executable} --mcp`}
            />
            <CommandBlock
              label="The macrec command"
              description="Installed with Homebrew, it's already on your PATH. Otherwise, link it once. Then try macrec help."
              text={link}
            />
          </>
        )}
      </Section>
      <Section title="Connected now">
        {error && <p className="py-3 text-bad-text">{error}</p>}
        {agents && agents.connected.length === 0 && (
          <p className="py-3 text-muted-foreground">No agent is connected.</p>
        )}
        {agents?.connected.map((a) => (
          <Row
            key={a.id}
            label={
              <span className="flex items-center gap-2">
                {a.app}
                {a.recording && (
                  <span className="rounded-full bg-primary/15 px-2 py-0.5 text-xs text-primary">
                    Recording
                  </span>
                )}
                {a.allowedUntilDisconnect && (
                  <span className="rounded-full px-2 py-0.5 text-xs text-muted-foreground well">
                    Allowed until it disconnects
                  </span>
                )}
              </span>
            }
            description={
              <>
                {a.signed ? (
                  <ShieldCheckIcon className="mr-1 inline size-3.5 text-ok-text" />
                ) : (
                  <ShieldAlertIcon className="mr-1 inline size-3.5 text-warn-text" />
                )}
                {a.detail}
                {a.client && ` · calls itself “${a.client}”`}
                {` · since ${when(a.since)}`}
              </>
            }
          >
            <Button
              variant="outline"
              size="sm"
              onClick={() =>
                void run(() => api.disconnectAgent(a.id), {
                  success: `${a.app} disconnected`,
                  error: "Couldn't disconnect it",
                }).then((v) => v && setLive(v))
              }
            >
              Disconnect
            </Button>
          </Row>
        ))}
      </Section>
      <Section
        title="Recent activity"
        description="What agents asked for, and what you answered."
      >
        {agents && agents.activity.length === 0 && (
          <p className="py-3 text-muted-foreground">Nothing yet.</p>
        )}
        {agents && agents.activity.length > 0 && (
          <ul className="flex flex-col divide-y divide-border text-sm">
            {agents.activity.map((x, i) => (
              <li key={i} className="flex min-w-0 items-baseline gap-3 py-2">
                <span className="w-28 shrink-0 text-xs text-muted-foreground tabular-nums">
                  {when(x.at)}
                </span>
                <span className="min-w-0 flex-1 truncate">
                  <span className="font-medium">{x.app}</span>{" "}
                  {activityText(x.action, x.outcome)}
                  {x.detail && (
                    <span className="text-muted-foreground"> · {x.detail}</span>
                  )}
                </span>
              </li>
            ))}
          </ul>
        )}
      </Section>
    </>
  )
}

function activityText(action: string, outcome: string) {
  if (action === "connected") return outcome
  if (action === "stopped") return `stopped its recording (${outcome})`
  if (action === "record") return `asked to record: ${outcome}`
  if (action === "upload") return `asked to upload: ${outcome}`
  return `${action}: ${outcome}`
}

// ---- Storage

function StorageSection({ s, patch }: P) {
  const storage = useFetch(() => api.storage())
  return (
    <>
      <Section
        title="Recordings folder"
        description="New recordings go here. Existing ones stay where they are."
      >
        <Row
          label={
            <span className="font-mono text-xs break-all">
              {s.recordingsFolder}
            </span>
          }
        >
          <Button
            variant="outline"
            size="sm"
            onClick={() =>
              run(() => api.revealFolder("recordings"), {
                error: "Could not show the folder",
              })
            }
          >
            <FolderOpenIcon />
            Show in Finder
          </Button>
          <Button
            variant="outline"
            size="sm"
            onClick={() =>
              run(() => api.chooseFolder(), {
                success: (v) =>
                  v.path
                    ? { title: "Folder changed", description: v.path }
                    : null,
                error: "Could not change the folder",
              })
            }
          >
            Choose…
          </Button>
        </Row>
      </Section>
      <section aria-label="Space used" className="flex flex-col gap-3">
        <div className="flex items-end justify-between">
          <h2 className="section-title">Space used</h2>
          <Button variant="ghost" size="sm" onClick={storage.reload}>
            Check again
          </Button>
        </div>
        {storage.error ? (
          <p className="text-bad-text">{storage.error}</p>
        ) : (
          <StorageSummary storage={storage.data} className="border-y py-4" />
        )}
      </section>
      <FreeUpSpace onFreed={storage.reload} />
      <Section title="Cleanup">
        <Row
          label="After upload"
          description={
            <>
              {afterUploads.find((o) => o.value === s.afterUpload)?.label}.{" "}
              <Link
                href="/settings/uploads"
                className="text-primary hover:underline"
              >
                Change in Uploads
              </Link>
            </>
          }
        />
        <Toggle
          s={s}
          patch={patch}
          k="confirmDelete"
          label="Ask before deleting files after an upload"
          disabled={s.afterUpload === "keep"}
        />
        <RawRetention s={s} patch={patch} />
      </Section>
    </>
  )
}

const rawDays = [
  { value: "never", label: "Never" },
  ...[1, 3, 7, 14, 30].map((d) => ({
    value: String(d),
    label: d === 1 ? "After 1 day" : `After ${d} days`,
  })),
]

// RawRetention: "Delete raw captures" after N days, once there's an export.
// Turning it on (or shortening it) can delete files at once, so it asks first.
function RawRetention({ s, patch }: P) {
  const [asking, setAsking] = React.useState<number | null>(null)
  const current = s.deleteRawAfterDays
  const set = (days: number | null) => void patch({ deleteRawAfterDays: days })
  return (
    <>
      <Row
        label="Delete raw captures"
        description={
          current
            ? `Raw captures go ${current === 1 ? "a day" : `${current} days`} after recording, once there's an export. The export stays.`
            : "Keep raw captures until you delete them. Turn this on to free space automatically."
        }
      >
        <Choice
          label="Delete raw captures"
          className="w-40"
          value={current ? String(current) : "never"}
          options={rawDays}
          onChange={(v) => {
            const days = v === "never" ? null : Number(v)
            if (days !== null && (current === null || days < current))
              setAsking(days)
            else set(days)
          }}
        />
      </Row>
      <AlertDialog
        open={asking !== null}
        onOpenChange={(open) => !open && setAsking(null)}
      >
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>
              Delete raw captures after{" "}
              {asking === 1 ? "1 day" : `${asking} days`}?
            </AlertDialogTitle>
            <AlertDialogDescription>
              Recordings older than that, with an export on this Mac, lose their
              raw capture now, and others as they get that old. The export
              stays. Without the raw capture, a recording can't be trimmed,
              exported again or transcribed again.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Keep them</AlertDialogCancel>
            <AlertDialogAction
              variant="destructive"
              onClick={() => {
                set(asking)
                setAsking(null)
              }}
            >
              Delete after {asking === 1 ? "1 day" : `${asking} days`}
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  )
}

// ---- About

function AboutSection() {
  const about = useFetch(() => api.about())
  const { permissions } = useLive()
  const a = about.data
  return (
    <div className="flex max-w-3xl flex-col gap-8">
      <Section title="MacRec">
        <Row label="Version">
          {a ? (
            <span className="tabular-nums">{a.version}</span>
          ) : (
            <Skeleton className="h-5 w-16" />
          )}
        </Row>
        <Row
          label="ffmpeg"
          description={
            a && !a.ffmpeg ? (
              <span className="text-bad-text">
                Not found. Install it with{" "}
                <code className="font-mono">brew install ffmpeg</code>, then
                open MacRec again.
              </span>
            ) : (
              a?.ffmpeg && (
                <span className="font-mono text-xs">{a.ffmpeg.path}</span>
              )
            )
          }
        >
          {a?.ffmpeg && (
            <span className="tabular-nums">{a.ffmpeg.version}</span>
          )}
        </Row>
        <Row label="Address" description="This page, on this Mac only.">
          {a && <span className="font-mono text-xs">127.0.0.1:{a.port}</span>}
        </Row>
      </Section>
      <Section
        title="Permissions"
        description="macOS asks once; after a no, only System Settings can change it."
      >
        {(["screen", "microphone", "camera"] as PermissionKind[]).map((k) => (
          <Row
            key={k}
            label={permissionText[k].title}
            description={permissionText[k].why}
          >
            <PermissionState value={permissions?.[k]} />
            <FixButton kind={k} value={permissions?.[k]} />
          </Row>
        ))}
      </Section>
      <Section title="Files">
        <Row
          label="Recordings"
          description={
            a && (
              <span className="font-mono text-xs break-all">
                {a.folders.recordings}
              </span>
            )
          }
        >
          <Button
            variant="outline"
            size="sm"
            onClick={() =>
              run(() => api.revealFolder("recordings"), {
                error: "Could not show the folder",
              })
            }
          >
            <FolderOpenIcon />
            Show
          </Button>
        </Row>
        <Row
          label="Logs and app data"
          description={
            a && (
              <span className="font-mono text-xs break-all">
                {a.folders.support}
              </span>
            )
          }
        >
          <Button
            variant="outline"
            size="sm"
            onClick={() =>
              run(() => api.revealFolder("support"), {
                error: "Could not show the folder",
              })
            }
          >
            <FolderOpenIcon />
            Show
          </Button>
        </Row>
      </Section>
      <Section title="Help">
        <Row
          label="Documentation"
          description="Install, recording, uploads and fixing problems."
        >
          <Button variant="outline" size="sm" asChild>
            <a
              href={a?.docs ?? "https://docs.phuzle.com/macrec"}
              target="_blank"
              rel="noreferrer"
            >
              <BookOpenIcon />
              docs.phuzle.com/macrec
              <ExternalLinkIcon />
            </a>
          </Button>
        </Row>
        <Row
          label="First-run setup"
          description="Permissions, ffmpeg, the shortcut and a test recording."
        >
          <Button variant="outline" size="sm" asChild>
            <Link href="/welcome">Open</Link>
          </Button>
        </Row>
      </Section>
    </div>
  )
}
