import * as React from "react"
import {
  ClapperboardIcon,
  CloudUploadIcon,
  FilmIcon,
  HardDriveIcon,
  InfoIcon,
  KeyboardIcon,
  MonitorIcon,
  MoonIcon,
  SparklesIcon,
  SunIcon,
  SunMoonIcon,
  Volume2Icon,
  ZoomInIcon,
} from "lucide-react"

import { BrandMark } from "@/components/brand-mark"
import { useTheme } from "@/components/theme-provider"
import {
  Sidebar,
  SidebarContent,
  SidebarFooter,
  SidebarGroup,
  SidebarGroupContent,
  SidebarGroupLabel,
  SidebarHeader,
  SidebarMenu,
  SidebarMenuBadge,
  SidebarMenuButton,
  SidebarMenuItem,
  useSidebar,
} from "@/components/ui/sidebar"
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuRadioGroup,
  DropdownMenuRadioItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu"
import { Link, type Route, type SettingsSection } from "@/lib/router"
import { useLive } from "@/lib/use-live"
import { cn } from "@/lib/utils"
import { sectionTitle } from "@/pages/settings"

const sectionIcon: Record<SettingsSection, React.ComponentType> = {
  recording: MonitorIcon,
  audio: Volume2Icon,
  "auto-zoom": ZoomInIcon,
  export: FilmIcon,
  uploads: CloudUploadIcon,
  shortcuts: KeyboardIcon,
  storage: HardDriveIcon,
  about: InfoIcon,
}

// AppSidebar is ferrybox's side panel with MacRec's pages: the library, the
// settings sections, and at the bottom the theme and whether the app answers.
export function AppSidebar({ route }: { route: Route }) {
  const { items, connection } = useLive()
  const { setOpenMobile } = useSidebar()
  React.useEffect(() => setOpenMobile(false), [route, setOpenMobile])
  const failed = items?.filter((r) => r.status === "failed").length ?? 0
  return (
    <Sidebar collapsible="offcanvas">
      <SidebarHeader className="h-14 justify-center border-b">
        <Link
          href="/"
          className="flex items-center gap-2.5 rounded-md px-1.5 outline-none focus-visible:ring-2 focus-visible:ring-sidebar-ring"
        >
          <BrandMark className="size-7" />
          <span className="font-semibold tracking-tight">MacRec</span>
        </Link>
      </SidebarHeader>
      <SidebarContent className="py-2">
        <SidebarGroup>
          <SidebarGroupContent>
            <SidebarMenu>
              <SidebarMenuItem>
                <SidebarMenuButton
                  asChild
                  isActive={
                    route.page === "library" || route.page === "recording"
                  }
                >
                  <Link
                    href="/"
                    aria-current={route.page === "library" ? "page" : undefined}
                  >
                    <ClapperboardIcon />
                    <span>Library</span>
                  </Link>
                </SidebarMenuButton>
                {items && (
                  <SidebarMenuBadge
                    className={cn(failed > 0 && "text-bad-text!")}
                    aria-label={
                      failed ? `${failed} failed` : `${items.length} recordings`
                    }
                  >
                    {failed > 0 ? `${failed} failed` : items.length}
                  </SidebarMenuBadge>
                )}
              </SidebarMenuItem>
              <SidebarMenuItem>
                <SidebarMenuButton asChild isActive={route.page === "welcome"}>
                  <Link
                    href="/welcome"
                    aria-current={route.page === "welcome" ? "page" : undefined}
                  >
                    <SparklesIcon />
                    <span>Setup</span>
                  </Link>
                </SidebarMenuButton>
              </SidebarMenuItem>
            </SidebarMenu>
          </SidebarGroupContent>
        </SidebarGroup>
        <SidebarGroup>
          <SidebarGroupLabel>Settings</SidebarGroupLabel>
          <SidebarGroupContent>
            <SidebarMenu>
              {(Object.keys(sectionTitle) as SettingsSection[]).map((s) => {
                const Icon = sectionIcon[s]
                const active = route.page === "settings" && route.section === s
                return (
                  <SidebarMenuItem key={s}>
                    <SidebarMenuButton asChild isActive={active}>
                      <Link
                        href={`/settings/${s}`}
                        aria-current={active ? "page" : undefined}
                      >
                        <Icon />
                        <span>{sectionTitle[s]}</span>
                      </Link>
                    </SidebarMenuButton>
                  </SidebarMenuItem>
                )
              })}
            </SidebarMenu>
          </SidebarGroupContent>
        </SidebarGroup>
      </SidebarContent>
      <SidebarFooter>
        <div className="flex items-center justify-between gap-2 px-1">
          <span
            className="flex items-center gap-2 text-xs text-muted-foreground"
            role="status"
          >
            <span
              className={cn(
                "size-2 rounded-full",
                connection === "open"
                  ? "bg-ok"
                  : connection === "lost"
                    ? "bg-bad"
                    : "bg-idle"
              )}
            />
            {connection === "open"
              ? "Connected"
              : connection === "lost"
                ? "Reconnecting…"
                : "Connecting…"}
          </span>
          <ThemeMenu />
        </div>
      </SidebarFooter>
    </Sidebar>
  )
}

function ThemeMenu() {
  const { theme, setTheme } = useTheme()
  const Icon =
    theme === "dark" ? MoonIcon : theme === "light" ? SunIcon : SunMoonIcon
  return (
    <DropdownMenu>
      <DropdownMenuTrigger asChild>
        <button
          type="button"
          aria-label="Theme"
          className="flex size-7 items-center justify-center rounded-md text-muted-foreground outline-none hover:bg-sidebar-accent hover:text-sidebar-accent-foreground focus-visible:ring-2 focus-visible:ring-sidebar-ring"
        >
          <Icon className="size-4" />
        </button>
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end" side="top">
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
      </DropdownMenuContent>
    </DropdownMenu>
  )
}
