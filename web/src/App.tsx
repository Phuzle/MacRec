import * as React from "react"
import { LockIcon, WifiOffIcon } from "lucide-react"

import { BrandMark } from "@/components/brand-mark"
import { RecordingBar } from "@/components/recording-bar"
import { SetupBanner, setupGaps } from "@/components/setup-banner"
import { TopNav } from "@/components/top-nav"
import {
  Empty,
  EmptyDescription,
  EmptyHeader,
  EmptyTitle,
} from "@/components/ui/empty"
import { Toaster } from "@/components/ui/sonner"
import { setSignedOutHandler } from "@/lib/api"
import { pageTitle } from "@/lib/live"
import { Link, navigate, routeFor, usePath, type Route } from "@/lib/router"
import { useLive } from "@/lib/use-live"
import { LibraryPage } from "@/pages/library"
import { RecordingPage } from "@/pages/recording"
import { SettingsPage, sectionTitle } from "@/pages/settings"
import { WelcomePage } from "@/pages/welcome"

export function App() {
  const { hellos } = useLive()
  const [signedOut, setSignedOut] = React.useState(false)
  // The hello count when the sign-in page came up: the stream keeps retrying,
  // and a new hello means this browser is signed in again (from another tab).
  const [signedOutAt, setSignedOutAt] = React.useState<number | null>(null)
  React.useEffect(() => {
    setSignedOutHandler(() => setSignedOut(true))
    return () => setSignedOutHandler(undefined)
  }, [])
  if (signedOut && signedOutAt === null) setSignedOutAt(hellos)
  if (signedOut && signedOutAt !== null && hellos > signedOutAt) {
    setSignedOut(false)
    setSignedOutAt(null)
  }
  if (signedOut) return <SignedOut />
  return <Shell />
}

function Shell() {
  const path = usePath()
  const route = routeFor(path)
  const { recorder, mic, settings, items, connection, permissions } = useLive()
  const gaps = setupGaps(settings, permissions)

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

  return (
    <div className="relative min-h-svh">
      <div className="app-halo" aria-hidden>
        <i />
        <b />
      </div>
      <div className="relative z-10 mx-auto flex min-h-svh w-full max-w-[78rem] flex-col gap-4 px-3 pt-3 pb-8 sm:px-6">
        <TopNav route={route} />
        {gaps && route.page !== "welcome" && <SetupBanner gaps={gaps} />}
        <RecordingBar state={recorder} mic={mic} />
        {connection === "lost" && (
          <div
            role="alert"
            className="flex items-center gap-2 rounded-xl px-4 py-2 text-warn-text glass"
          >
            <WifiOffIcon className="size-4" />
            MacRec is not answering. Is it still running in the menu bar? This
            page reconnects by itself.
          </div>
        )}
        <main
          className="flex w-full flex-1 flex-col gap-6 px-1 pt-2 sm:px-2"
          data-page={route.page}
        >
          {route.page === "library" && <LibraryPage />}
          {route.page === "recording" && (
            <RecordingPage key={route.id} id={route.id} />
          )}
          {route.page === "settings" && (
            <SettingsPage section={route.section} />
          )}
          {route.page === "welcome" && <WelcomePage step={route.step} />}
          {route.page === "missing" && (
            <Empty className="glass">
              <EmptyHeader>
                <EmptyTitle>No such page</EmptyTitle>
                <EmptyDescription>
                  <Link href="/">Go to the library</Link>
                </EmptyDescription>
              </EmptyHeader>
            </Empty>
          )}
        </main>
      </div>
      <Toaster position="bottom-right" />
    </div>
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
