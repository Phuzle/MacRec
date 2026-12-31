import {
  CircleIcon,
  ClapperboardIcon,
  HardDriveIcon,
  MoonIcon,
  SettingsIcon,
  SparklesIcon,
  SunIcon,
  SunMoonIcon,
} from "lucide-react"

import { BrandMark } from "@/components/brand-mark"
import { StorageSummary } from "@/components/storage-summary"
import { useTheme } from "@/components/theme-provider"
import { Button } from "@/components/ui/button"
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuRadioGroup,
  DropdownMenuRadioItem,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu"
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/components/ui/popover"
import { api } from "@/lib/api"
import { run } from "@/lib/actions"
import { bytes, shortcutKeys } from "@/lib/format"
import { isLive } from "@/lib/live"
import { Link, navigate, type Route } from "@/lib/router"
import { useFetch } from "@/lib/use-fetch"
import { useLive } from "@/lib/use-live"
import { cn } from "@/lib/utils"

type Item = {
  id: "library" | "settings"
  label: string
  href: string
  icon: React.ComponentType<{ className?: string }>
}

const items: Item[] = [
  { id: "library", label: "Library", href: "/", icon: ClapperboardIcon },
  {
    id: "settings",
    label: "Settings",
    href: "/settings/recording",
    icon: SettingsIcon,
  },
]

// TopNav is the floating glass header: the sections, storage, the theme and
// Record. It replaces the side panel, which was mostly empty.
export function TopNav({ route }: { route: Route }) {
  const { recorder, settings, connection } = useLive()
  // Starred, Uploaded and Failed are the library's own filters, below.
  const current: Item["id"] | null =
    route.page === "settings"
      ? "settings"
      : route.page === "library" || route.page === "recording"
        ? "library"
        : null
  const idle = !isLive(recorder)
  return (
    <header
      data-top-nav
      className="sticky top-3 z-30 flex flex-wrap items-center gap-2 rounded-2xl py-1.5 pr-1.5 pl-2.5 glass-bar"
    >
      <Link
        href="/"
        className="mr-1 flex items-center gap-2 rounded-lg outline-none focus-visible:ring-2 focus-visible:ring-ring"
      >
        <BrandMark className="size-7" />
        <span className="font-semibold tracking-tight max-md:sr-only">
          MacRec
        </span>
      </Link>
      <nav
        aria-label="Sections"
        className="flex gap-0.5 rounded-full p-0.5 well"
      >
        {items.map((it) => {
          const on = current === it.id
          return (
            <Link
              key={it.id}
              href={it.href}
              aria-current={on ? "page" : undefined}
              className={cn(
                "relative isolate flex h-7 press items-center rounded-full px-2.5 text-sm outline-none focus-visible:ring-2 focus-visible:ring-ring",
                on
                  ? "text-foreground"
                  : "text-muted-foreground hover:text-foreground"
              )}
            >
              {/* The pill behind the current section: a page change slides
                  it to the new one (index.css, nav-indicator). */}
              {on && (
                <span
                  aria-hidden
                  className="absolute inset-0 -z-10 rounded-full bg-card shadow-sm [view-transition-name:nav-indicator] dark:bg-white/10 dark:shadow-[inset_0_1px_0_rgb(255_255_255/0.1),0_1px_3px_rgb(0_0_0/0.6)]"
                />
              )}
              <span
                className="flex items-center gap-1.5"
                style={{ viewTransitionName: `nav-${it.id}` }}
              >
                <it.icon className="size-3.5" aria-hidden />
                <span className="max-sm:sr-only">{it.label}</span>
              </span>
            </Link>
          )
        })}
      </nav>
      <div className="ml-auto flex items-center gap-1.5">
        <StoragePill />
        <span
          role="status"
          title={
            connection === "open"
              ? "Connected to MacRec"
              : connection === "lost"
                ? "Reconnecting…"
                : "Connecting…"
          }
          className="flex size-7 items-center justify-center"
        >
          <span
            className={cn(
              "size-2 rounded-full",
              connection === "open"
                ? "bg-ok shadow-[0_0_10px_var(--ok)]"
                : connection === "lost"
                  ? "bg-bad"
                  : "bg-idle"
            )}
          />
          <span className="sr-only">
            {connection === "open"
              ? "Connected"
              : connection === "lost"
                ? "Reconnecting"
                : "Connecting"}
          </span>
        </span>
        <MoreMenu />
        <Button
          size="sm"
          disabled={!idle || recorder?.storage?.level === "full"}
          title={
            idle && recorder?.storage?.level === "full"
              ? "Not enough disk space to record. Free up space in Settings › Storage."
              : undefined
          }
          onClick={() =>
            run(() => api.start(), { error: "Could not start recording" })
          }
          className="h-8 gap-1.5 px-3 font-semibold"
        >
          <CircleIcon className="size-2.5! fill-current" aria-hidden />
          Record
          {settings?.shortcutRecord && (
            <span className="font-mono text-[11px] opacity-65 max-md:hidden">
              {shortcutKeys(settings.shortcutRecord).join("")}
            </span>
          )}
        </Button>
      </div>
    </header>
  )
}

function StoragePill() {
  const { items } = useLive()
  const storage = useFetch(() => api.storage(), [items?.length])
  const s = storage.data
  const localTotal = s ? s.local.usedBytes + s.local.freeBytes : 0
  const localPart = s && localTotal > 0 ? s.local.usedBytes / localTotal : 0
  const drivePart =
    s?.drive?.limitBytes && s.drive.limitBytes > 0
      ? s.drive.usedBytes / s.drive.limitBytes
      : undefined
  return (
    <Popover>
      <PopoverTrigger asChild>
        <button
          type="button"
          aria-label={
            s ? `Storage: ${bytes(s.local.usedBytes)} on this Mac` : "Storage"
          }
          className="flex h-8 items-center gap-2 rounded-lg border border-border px-2.5 text-xs text-muted-foreground outline-none hover:text-foreground focus-visible:ring-2 focus-visible:ring-ring"
        >
          <HardDriveIcon className="size-3.5" aria-hidden />
          <span
            className="flex w-12 flex-col gap-[3px] max-sm:hidden"
            aria-hidden
          >
            <Bar part={localPart} accent />
            {drivePart !== undefined && <Bar part={drivePart} />}
          </span>
          <span className="font-mono tabular-nums">
            {s ? bytes(s.local.usedBytes) : "…"}
          </span>
        </button>
      </PopoverTrigger>
      <PopoverContent align="end" className="w-[min(36rem,92vw)]">
        <StorageSummary storage={s} className="lg:grid-cols-2" />
      </PopoverContent>
    </Popover>
  )
}

function Bar({ part, accent }: { part: number; accent?: boolean }) {
  return (
    <span className="h-[3px] rounded-full bg-foreground/10">
      <span
        className={cn(
          "block h-full rounded-full",
          accent ? "bg-primary" : "bg-foreground/60"
        )}
        style={{ width: `${Math.min(100, Math.max(2, part * 100))}%` }}
      />
    </span>
  )
}

// MoreMenu: the theme and the setup steps.
function MoreMenu() {
  const { theme, setTheme } = useTheme()
  const Icon =
    theme === "dark" ? MoonIcon : theme === "light" ? SunIcon : SunMoonIcon
  return (
    <DropdownMenu>
      <DropdownMenuTrigger asChild>
        <Button variant="ghost" size="icon" aria-label="Theme and setup">
          <Icon />
        </Button>
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end">
        <DropdownMenuLabel>Theme</DropdownMenuLabel>
        <DropdownMenuRadioGroup
          value={theme}
          onValueChange={(v) => setTheme(v as typeof theme)}
        >
          <DropdownMenuRadioItem value="light">Light</DropdownMenuRadioItem>
          <DropdownMenuRadioItem value="dark">Dark</DropdownMenuRadioItem>
          <DropdownMenuRadioItem value="system">
            Like the Mac
          </DropdownMenuRadioItem>
        </DropdownMenuRadioGroup>
        <DropdownMenuSeparator />
        <DropdownMenuItem onSelect={() => navigate("/welcome")}>
          <SparklesIcon />
          Setup steps
        </DropdownMenuItem>
      </DropdownMenuContent>
    </DropdownMenu>
  )
}
