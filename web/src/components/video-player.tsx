import * as React from "react"
import { Slider as SliderPrimitive } from "radix-ui"
import {
  CaptionsIcon,
  CaptionsOffIcon,
  MaximizeIcon,
  MinimizeIcon,
  PauseIcon,
  PlayIcon,
  RotateCcwIcon,
  RotateCwIcon,
  Volume1Icon,
  Volume2Icon,
  VolumeXIcon,
} from "lucide-react"

import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuLabel,
  DropdownMenuRadioGroup,
  DropdownMenuRadioItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu"
import { duration } from "@/lib/format"
import {
  busyElsewhere,
  controlKeeps,
  nextSpeed,
  playerKey,
  speeds,
  type PlayerAction,
} from "@/lib/player-keys"
import { cn } from "@/lib/utils"

type Props = Omit<React.ComponentProps<"video">, "controls"> & {
  // A captions <track> is among the children: show the captions button.
  hasCaptions?: boolean
}

// VideoPlayer: a <video> with the app's own controls. Before it plays, the
// poster and a play button in the middle; then a seek bar, play/pause,
// volume, the time, speed, captions and full screen, hidden while playing
// until the pointer moves. The page keeps its own ref and event handlers.
export function VideoPlayer({
  ref,
  hasCaptions,
  className,
  children,
  onPlay,
  onPause,
  onTimeUpdate,
  onLoadedMetadata,
  onDurationChange,
  onVolumeChange,
  onRateChange,
  ...props
}: Props) {
  const box = React.useRef<HTMLDivElement>(null)
  // The same element, for the speed menu to open inside it in full screen.
  const [boxEl, setBoxEl] = React.useState<HTMLDivElement | null>(null)
  const setBox = React.useCallback((el: HTMLDivElement | null) => {
    box.current = el
    setBoxEl(el)
  }, [])
  const video = React.useRef<HTMLVideoElement | null>(null)
  const setVideo = React.useCallback(
    (v: HTMLVideoElement | null) => {
      video.current = v
      if (typeof ref === "function") ref(v)
      else if (ref) ref.current = v
    },
    [ref]
  )
  const [playing, setPlaying] = React.useState(false)
  const [started, setStarted] = React.useState(false)
  const [time, setTime] = React.useState(0)
  const [length, setLength] = React.useState(0)
  const [volume, setVolume] = React.useState(1)
  const [muted, setMuted] = React.useState(false)
  const [rate, setRate] = React.useState(1)
  const [captionsOn, setCaptionsOn] = React.useState(false)
  const [full, setFull] = React.useState(false)
  const [awake, setAwake] = React.useState(true)
  const [menuOpen, setMenuOpen] = React.useState(false)
  // While dragging the seek bar, the bar shows the drag, not the playhead.
  const [scrub, setScrub] = React.useState<number | null>(null)
  const sleep = React.useRef<ReturnType<typeof setTimeout> | undefined>(
    undefined
  )
  // What a key just did ("+10 s", "Volume 40%"), shown for a moment.
  const [flash, setFlash] = React.useState<{ text: string; n: number } | null>(
    null
  )
  const flashTimer = React.useRef<ReturnType<typeof setTimeout> | undefined>(
    undefined
  )
  const say = React.useCallback((text: string) => {
    setFlash((f) => ({ text, n: (f?.n ?? 0) + 1 }))
    clearTimeout(flashTimer.current)
    flashTimer.current = setTimeout(() => setFlash(null), 700)
  }, [])

  // The volume, from this browser's last visit.
  React.useEffect(() => {
    const v = video.current
    if (!v) return
    const saved = localStorage.getItem("macrec.volume")
    const x = saved === null ? NaN : Number(saved)
    if (x >= 0 && x <= 1) v.volume = x
    v.muted = localStorage.getItem("macrec.muted") === "1"
  }, [props.src])

  // Captions: the track is shown or hidden by the button. A new track (the
  // transcript was edited) starts disabled, so set it again when one is added.
  React.useEffect(() => {
    const v = video.current
    if (!v) return
    const apply = () => {
      for (const t of Array.from(v.textTracks))
        t.mode = captionsOn ? "showing" : "hidden"
    }
    apply()
    v.textTracks.addEventListener("addtrack", apply)
    return () => v.textTracks.removeEventListener("addtrack", apply)
  }, [captionsOn, children])

  React.useEffect(() => {
    const on = () => setFull(document.fullscreenElement === box.current)
    document.addEventListener("fullscreenchange", on)
    return () => document.removeEventListener("fullscreenchange", on)
  }, [])

  React.useEffect(
    () => () => {
      clearTimeout(sleep.current)
      clearTimeout(flashTimer.current)
    },
    []
  )

  const wake = () => {
    setAwake(true)
    clearTimeout(sleep.current)
    sleep.current = setTimeout(() => setAwake(false), 2500)
  }

  const toggle = () => {
    const v = video.current
    if (!v) return
    if (v.paused || v.ended) void v.play()
    else v.pause()
  }
  const seek = (t: number) => {
    const v = video.current
    if (!v) return
    v.currentTime = Math.min(Math.max(0, t), v.duration || t)
    setTime(v.currentTime)
  }
  const toggleFull = () => {
    if (document.fullscreenElement) void document.exitFullscreen()
    else void box.current?.requestFullscreen?.()
  }
  const toggleMute = () => {
    const v = video.current
    if (!v) return
    v.muted = !v.muted
    if (!v.muted && v.volume === 0) v.volume = 0.5
  }

  const act = (a: PlayerAction) => {
    const v = video.current
    if (!v) return
    switch (a.do) {
      case "toggle":
        toggle()
        break
      case "seekBy":
        seek(v.currentTime + a.seconds)
        say(`${a.seconds > 0 ? "+" : "−"}${Math.abs(a.seconds)} s`)
        break
      case "seekTo":
        if (Number.isFinite(v.duration)) seek(v.duration * a.part)
        break
      case "frame":
        if (!v.paused) return
        seek(v.currentTime + a.step / frameRate)
        break
      case "volumeBy": {
        const x = Math.round(Math.min(1, Math.max(0, v.volume + a.by)) * 100)
        v.volume = x / 100
        v.muted = x === 0
        say(`Volume ${x}%`)
        break
      }
      case "mute":
        toggleMute()
        say(v.muted ? "Muted" : `Volume ${Math.round(v.volume * 100)}%`)
        break
      case "full":
        toggleFull()
        break
      case "captions":
        if (!hasCaptions) return
        say(captionsOn ? "Captions off" : "Captions on")
        setCaptionsOn(!captionsOn)
        break
      case "speed":
        v.playbackRate = nextSpeed(v.playbackRate, a.step)
        say(`${v.playbackRate}×`)
        break
    }
    wake()
  }
  // The newest act, for the window's key listener (set up once).
  const actRef = React.useRef(act)
  React.useEffect(() => {
    actRef.current = act
  })

  // Keys work anywhere on the page, as on YouTube, unless something else
  // that uses keys (a text box, a button, the trim handles) has the focus.
  React.useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const a = playerKey(e)
      const t = e.target instanceof Element ? e.target : null
      if (!a || e.defaultPrevented || !box.current) return
      if (t && box.current.contains(t)) {
        if (t !== box.current && controlKeeps(e.key, t)) return
      } else if (t && t !== document.body && busyElsewhere(t)) return
      e.preventDefault()
      actRef.current(a)
    }
    window.addEventListener("keydown", onKey)
    return () => window.removeEventListener("keydown", onKey)
  }, [])

  const shown = !playing || awake || menuOpen || scrub !== null
  const level = muted ? 0 : volume
  const VolumeIcon =
    level === 0 ? VolumeXIcon : level < 0.5 ? Volume1Icon : Volume2Icon
  const at = scrub ?? time

  return (
    <div
      ref={setBox}
      tabIndex={0}
      role="region"
      aria-label="Video player"
      data-player
      onPointerMove={wake}
      onPointerLeave={() => playing && setAwake(false)}
      className={cn(
        "group/player relative size-full bg-black outline-none focus-visible:ring-2 focus-visible:ring-ring",
        !shown && "cursor-none",
        className
      )}
    >
      <video
        ref={setVideo}
        {...props}
        playsInline
        className="size-full object-contain"
        onClick={() => {
          toggle()
          box.current?.focus({ preventScroll: true })
        }}
        onDoubleClick={toggleFull}
        onPlay={(e) => {
          setPlaying(true)
          setStarted(true)
          wake()
          onPlay?.(e)
        }}
        onPause={(e) => {
          setPlaying(false)
          setAwake(true)
          onPause?.(e)
        }}
        onTimeUpdate={(e) => {
          setTime(e.currentTarget.currentTime)
          onTimeUpdate?.(e)
        }}
        onLoadedMetadata={(e) => {
          const d = e.currentTarget.duration
          if (Number.isFinite(d)) setLength(d)
          setTime(e.currentTarget.currentTime)
          onLoadedMetadata?.(e)
        }}
        onDurationChange={(e) => {
          const d = e.currentTarget.duration
          if (Number.isFinite(d)) setLength(d)
          onDurationChange?.(e)
        }}
        onVolumeChange={(e) => {
          const v = e.currentTarget
          setVolume(v.volume)
          setMuted(v.muted)
          localStorage.setItem("macrec.volume", String(v.volume))
          localStorage.setItem("macrec.muted", v.muted ? "1" : "0")
          onVolumeChange?.(e)
        }}
        onRateChange={(e) => {
          setRate(e.currentTarget.playbackRate)
          onRateChange?.(e)
        }}
      >
        {children}
      </video>

      {!playing && (
        <button
          type="button"
          onClick={() => {
            toggle()
            box.current?.focus({ preventScroll: true })
          }}
          aria-label="Play"
          className={cn(
            "absolute top-1/2 left-1/2 flex size-16 -translate-x-1/2 -translate-y-1/2 items-center justify-center rounded-full bg-black/45 text-white shadow-[0_0_0_1px_rgb(255_255_255/0.18),0_10px_30px_-6px_rgb(0_0_0/0.8)] backdrop-blur-md transition-transform outline-none hover:scale-105 hover:bg-black/60 focus-visible:ring-2 focus-visible:ring-ring",
            started && "size-14"
          )}
        >
          <PlayIcon className="ml-1 size-7 fill-current" aria-hidden />
        </button>
      )}

      {flash && (
        <div
          key={flash.n}
          role="status"
          className="pointer-events-none absolute top-6 left-1/2 -translate-x-1/2 animate-in rounded-full bg-black/60 px-3.5 py-1.5 font-mono text-sm font-medium text-white tabular-nums shadow-lg backdrop-blur-md duration-150 fade-in-0 zoom-in-95"
        >
          {flash.text}
        </div>
      )}

      {started && (
        <div
          className={cn(
            "absolute inset-x-0 bottom-0 flex flex-col gap-1 bg-gradient-to-t from-black/75 via-black/35 to-transparent px-3 pt-8 pb-2 text-white transition-opacity duration-200",
            shown ? "opacity-100" : "pointer-events-none opacity-0"
          )}
        >
          <SliderPrimitive.Root
            aria-label="Seek"
            min={0}
            max={length || 1}
            step={0.1}
            value={[Math.min(at, length || 1)]}
            onValueChange={([t]) => setScrub(t)}
            onValueCommit={([t]) => {
              seek(t)
              setScrub(null)
            }}
            className="group/seek relative flex h-4 w-full cursor-pointer touch-none items-center select-none"
          >
            <SliderPrimitive.Track className="relative h-1 grow overflow-hidden rounded-full bg-white/25 transition-[height] group-hover/seek:h-1.5">
              <SliderPrimitive.Range className="absolute h-full bg-primary" />
            </SliderPrimitive.Track>
            <SliderPrimitive.Thumb
              aria-valuetext={`${duration(at)} of ${duration(length)}`}
              className="block size-3 rounded-full bg-white shadow-md outline-none group-hover/seek:size-3.5 focus-visible:ring-2 focus-visible:ring-ring"
            />
          </SliderPrimitive.Root>
          <div className="flex items-center gap-1">
            <ControlButton
              label={playing ? "Pause (K)" : "Play (K)"}
              onClick={toggle}
            >
              {playing ? (
                <PauseIcon className="fill-current" />
              ) : (
                <PlayIcon className="fill-current" />
              )}
            </ControlButton>
            <ControlButton
              label="Back 10 seconds (J)"
              onClick={() => act({ do: "seekBy", seconds: -10 })}
            >
              <SkipIcon back />
            </ControlButton>
            <ControlButton
              label="Forward 10 seconds (L)"
              onClick={() => act({ do: "seekBy", seconds: 10 })}
            >
              <SkipIcon />
            </ControlButton>
            <div className="group/vol flex items-center">
              <ControlButton
                label={level === 0 ? "Unmute (M)" : "Mute (M)"}
                onClick={toggleMute}
              >
                <VolumeIcon />
              </ControlButton>
              <SliderPrimitive.Root
                aria-label="Volume"
                min={0}
                max={1}
                step={0.05}
                value={[level]}
                onValueChange={([x]) => {
                  const v = video.current
                  if (!v) return
                  v.volume = x
                  v.muted = x === 0
                }}
                className="relative flex h-4 w-0 cursor-pointer touch-none items-center overflow-hidden opacity-0 transition-[width,opacity] select-none group-focus-within/vol:mx-1.5 group-focus-within/vol:w-16 group-focus-within/vol:opacity-100 group-hover/vol:mx-1.5 group-hover/vol:w-16 group-hover/vol:opacity-100"
              >
                <SliderPrimitive.Track className="relative h-1 grow overflow-hidden rounded-full bg-white/25">
                  <SliderPrimitive.Range className="absolute h-full bg-white" />
                </SliderPrimitive.Track>
                <SliderPrimitive.Thumb className="block size-3 rounded-full bg-white shadow-md outline-none focus-visible:ring-2 focus-visible:ring-ring" />
              </SliderPrimitive.Root>
            </div>
            <span className="px-1.5 font-mono text-xs text-white/85 tabular-nums">
              {duration(at)} / {duration(length)}
            </span>
            <div className="ml-auto flex items-center gap-1">
              <DropdownMenu onOpenChange={setMenuOpen}>
                <DropdownMenuTrigger asChild>
                  <button
                    type="button"
                    aria-label={`Speed: ${rate}×`}
                    title="Speed"
                    className="flex h-8 min-w-10 items-center justify-center rounded-md px-1.5 font-mono text-xs font-medium text-white/90 outline-none hover:bg-white/15 hover:text-white focus-visible:ring-2 focus-visible:ring-ring"
                  >
                    {rate}×
                  </button>
                </DropdownMenuTrigger>
                <DropdownMenuContent
                  align="end"
                  side="top"
                  container={boxEl}
                  onCloseAutoFocus={(e) => {
                    e.preventDefault()
                    box.current?.focus({ preventScroll: true })
                  }}
                >
                  <DropdownMenuLabel>Speed</DropdownMenuLabel>
                  <DropdownMenuRadioGroup
                    value={String(rate)}
                    onValueChange={(x) => {
                      const v = video.current
                      if (v) v.playbackRate = Number(x)
                    }}
                  >
                    {speeds.map((s) => (
                      <DropdownMenuRadioItem key={s} value={String(s)}>
                        {s === 1 ? "Normal" : `${s}×`}
                      </DropdownMenuRadioItem>
                    ))}
                  </DropdownMenuRadioGroup>
                </DropdownMenuContent>
              </DropdownMenu>
              {hasCaptions && (
                <ControlButton
                  label={captionsOn ? "Hide captions (C)" : "Show captions (C)"}
                  pressed={captionsOn}
                  onClick={() => setCaptionsOn((c) => !c)}
                >
                  {captionsOn ? <CaptionsIcon /> : <CaptionsOffIcon />}
                </ControlButton>
              )}
              <ControlButton
                label={full ? "Exit full screen (F)" : "Full screen (F)"}
                onClick={toggleFull}
              >
                {full ? <MinimizeIcon /> : <MaximizeIcon />}
              </ControlButton>
            </div>
          </div>
        </div>
      )}
    </div>
  )
}

// Frames are this long for "," and "." (recordings are 30 or 60 fps).
const frameRate = 30

// SkipIcon: a round arrow with 10 in it.
function SkipIcon({ back }: { back?: boolean }) {
  const Arrow = back ? RotateCcwIcon : RotateCwIcon
  return (
    <span className="relative flex size-5 items-center justify-center">
      <Arrow className="size-5!" strokeWidth={1.75} aria-hidden />
      <span className="absolute pt-px text-[7.5px] leading-none font-bold">
        10
      </span>
    </span>
  )
}

function ControlButton({
  label,
  pressed,
  onClick,
  children,
}: {
  label: string
  pressed?: boolean
  onClick: () => void
  children: React.ReactNode
}) {
  return (
    <button
      type="button"
      aria-label={label}
      aria-pressed={pressed}
      title={label}
      onClick={(e) => {
        onClick()
        // Clicked with the mouse: the player keeps the keys, so Space still
        // plays and pauses (on YouTube too), rather than pressing this again.
        if (e.detail > 0)
          e.currentTarget
            .closest<HTMLElement>("[data-player]")
            ?.focus({ preventScroll: true })
      }}
      className="flex size-8 items-center justify-center rounded-md text-white/90 outline-none hover:bg-white/15 hover:text-white focus-visible:ring-2 focus-visible:ring-ring [&_svg]:size-4"
    >
      {children}
    </button>
  )
}
