import * as React from "react"
import {
  ChevronRightIcon,
  CircleIcon,
  LockIcon,
  WifiOffIcon,
} from "lucide-react"

import { AppSidebar } from "@/components/app-sidebar"
import { BrandMark } from "@/components/brand-mark"
import { RecordingBar } from "@/components/recording-bar"
import { Button } from "@/components/ui/button"
import {
  Empty,
  EmptyDescription,
  EmptyHeader,
  EmptyTitle,
} from "@/components/ui/empty"
import { Separator } from "@/components/ui/separator"
import {
  SidebarInset,
  SidebarProvider,
  SidebarTrigger,
} from "@/components/ui/sidebar"
import { Toaster } from "@/components/ui/sonner"
import { api, setSignedOutHandler } from "@/lib/api"
import { run } from "@/lib/actions"
import { isLive, pageTitle } from "@/lib/live"
import { Link, navigate, routeFor, usePath, type Route } from "@/lib/router"
import { useLive } from "@/lib/use-live"
import { cn } from "@/lib/utils"
import { LibraryPage } from "@/pages/library"
import { RecordingPage } from "@/pages/recording"
import { SettingsPage, sectionTitle } from "@/pages/settings"
import { WelcomePage } from "@/pages/welcome"

export function App() {
  const [signedOut, setSignedOut] = React.useState(false)
  React.useEffect(() => {
    setSignedOutHandler(() => setSignedOut(true))
    return () => setSignedOutHandler(undefined)
  }, [])
  if (signedOut) return <SignedOut />
  return <Shell />
}

function Shell() {
  const path = usePath()
  const route = routeFor(path)
  const { recorder, mic, settings, items, connection } = useLive()

  const recordingTitle =
    route.page === "recording"
      ? items?.find((r) => r.id === route.id)?.title
      : undefined
  const name = pageName(route, recordingTitle)
  React.useEffect(() => {
    document.title = pageTitle(recorder, name)
  }, [recorder, name])

  // The first time, the library sends one to the welcome steps.
  const sent = React.useRef(false)
  React.useEffect(() => {
    if (sent.current || !settings) return
    sent.current = true
    if (!settings.onboarded && route.page === "library")
      navigate("/welcome", { replace: true })
  }, [settings, route.page])

  const idle = !isLive(recorder)
  return (
    <SidebarProvider>
      <AppSidebar route={route} />
      <SidebarInset className="min-w-0">
        <RecordingBar state={recorder} mic={mic} />
        <header className="top-bar flex h-14 shrink-0 items-center gap-2 border-b bg-background/90 px-3 backdrop-blur-md lg:px-4">
          <SidebarTrigger />
          <Separator
            orientation="vertical"
            className="mr-1 data-vertical:h-4 data-vertical:self-center"
          />
          <Crumbs route={route} name={name} />
          <div className="ml-auto flex items-center gap-2">
            {route.page !== "library" && idle && (
              <Button
                variant="outline"
                size="sm"
                onClick={() =>
                  run(() => api.start(), { error: "Could not start recording" })
                }
              >
                <CircleIcon className="fill-rec text-rec" />
                <span className="max-sm:sr-only">Record</span>
              </Button>
            )}
          </div>
        </header>
        {connection === "lost" && (
          <div
            role="alert"
            className="flex items-center gap-2 border-b bg-warn-soft px-4 py-2 text-warn-text"
          >
            <WifiOffIcon className="size-4" />
            MacRec is not answering. Is it still running in the menu bar? This
            page reconnects by itself.
          </div>
        )}
        <div
          className={cn(
            "mx-auto flex w-full max-w-[72rem] flex-1 flex-col gap-6 px-4 py-6 lg:px-10 lg:py-8"
          )}
          data-page={route.page}
        >
          {route.page === "library" && <LibraryPage />}
          {route.page === "recording" && (
            <RecordingPage key={route.id} id={route.id} />
          )}
          {route.page === "settings" && (
            <SettingsPage section={route.section} />
          )}
          {route.page === "welcome" && <WelcomePage />}
          {route.page === "missing" && (
            <Empty className="border">
              <EmptyHeader>
                <EmptyTitle>No such page</EmptyTitle>
                <EmptyDescription>
                  <Link href="/">Go to the library</Link>
                </EmptyDescription>
              </EmptyHeader>
            </Empty>
          )}
        </div>
      </SidebarInset>
      <Toaster position="bottom-right" />
    </SidebarProvider>
  )
}

function pageName(route: Route, recordingTitle?: string) {
  switch (route.page) {
    case "library":
      return "Library"
    case "recording":
      return recordingTitle ?? "Recording"
    case "settings":
      return `${sectionTitle[route.section]} settings`
    case "welcome":
      return "Welcome"
    default:
      return ""
  }
}

function Crumbs({ route, name }: { route: Route; name: string }) {
  const parts: { label: string; href?: string }[] =
    route.page === "recording"
      ? [{ label: "Library", href: "/" }, { label: name }]
      : route.page === "settings"
        ? [
            { label: "Settings", href: "/settings/recording" },
            { label: sectionTitle[route.section] },
          ]
        : [{ label: name || "MacRec" }]
  return (
    <nav aria-label="Breadcrumb" className="min-w-0">
      <ol className="flex min-w-0 items-center gap-1.5 text-sm">
        {parts.map((p, i) => (
          <li key={i} className="flex min-w-0 items-center gap-1.5">
            {i > 0 && (
              <ChevronRightIcon
                className="size-3.5 shrink-0 text-muted-foreground"
                aria-hidden
              />
            )}
            {p.href ? (
              <Link
                href={p.href}
                className="shrink-0 text-muted-foreground hover:text-foreground"
              >
                {p.label}
              </Link>
            ) : (
              <span className="truncate font-medium" aria-current="page">
                {p.label}
              </span>
            )}
          </li>
        ))}
      </ol>
    </nav>
  )
}

function SignedOut() {
  React.useEffect(() => {
    document.title = "Sign in · MacRec"
  }, [])
  return (
    <main className="flex min-h-svh items-center justify-center p-6">
      <div className="flex max-w-sm flex-col items-center gap-4 text-center">
        <BrandMark className="size-12" />
        <h1 className="flex items-center gap-2 page-title">
          <LockIcon className="size-5 text-muted-foreground" />
          Open MacRec from the menu bar
        </h1>
        <p className="text-muted-foreground">
          This page needs a fresh sign-in. Choose Open MacRec in the menu bar,
          and it opens here signed in.
        </p>
      </div>
    </main>
  )
}
