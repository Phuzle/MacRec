import * as React from "react"

import { changePage } from "@/lib/motion"

// A small router on the History API, as in ferrybox: the app serves
// index.html for every page path (docs/api.md, "Pages"), so these load
// directly too. Filters live in the query string, so links can be shared
// and Back works.
//
// A change of page runs through changePage (lib/motion.ts). While it waits
// for the old page's picture, the address has changed but the pages still
// read the old one ("shown"), so that nothing renders the new page early.
// The router keeps each history entry's scroll position itself, because
// the new page is drawn only after popstate.

type Entry = { key: string; from?: string }

const listeners = new Set<() => void>()
type Place = { pathname: string; search: string }
let shown: Place | null = null
// The address the pages last drew: popstate comes after the change.
let drawn: Place = { pathname: "", search: "" }
let currentKey = ""
const scrolls = new Map<string, number>()
let installed = false

const newKey = () => Math.random().toString(36).slice(2, 10)
const entry = () => window.history.state as Entry | null

function install() {
  if (installed) return
  installed = true
  if ("scrollRestoration" in window.history)
    window.history.scrollRestoration = "manual"
  if (!entry()?.key)
    window.history.replaceState({ ...entry(), key: newKey() }, "")
  currentKey = entry()!.key
  drawn = here()
  window.addEventListener("popstate", (e) => {
    scrolls.set(currentKey, window.scrollY)
    const before = shown ?? drawn
    currentKey = entry()?.key ?? newKey()
    const to = window.location.pathname
    const y = scrolls.get(currentKey) ?? 0
    // Safari's swipe back draws its own animation: don't add a second one.
    const own =
      (e as PopStateEvent & { hasUAVisualTransition?: boolean })
        .hasUAVisualTransition === true
    show(before, to, () => window.scrollTo(0, y), own)
  })
}

function here(): Place {
  return { pathname: window.location.pathname, search: window.location.search }
}

function current() {
  return shown ?? here()
}

function emit() {
  drawn = here()
  for (const l of listeners) l()
}

// show draws the page for the address, which already changed from before.
function show(before: Place, to: string, scroll: () => void, instant = false) {
  if (before.pathname === to || instant || samePage(before.pathname, to)) {
    shown = null
    emit()
    if (before.pathname !== to) scroll()
    return
  }
  shown = before
  changePage(
    () => {
      shown = null
      emit()
      scroll()
    },
    sharedRecording(before.pathname, to)
  )
}

// Pages that animate their own sub-pages (the first-run steps) change
// without a page transition between them.
// Moving between the welcome steps, or between settings sections, stays
// on one page: the page animates its own content instead.
function samePage(from: string, to: string) {
  const a = routeFor(from).page
  return (a === "welcome" || a === "settings") && routeFor(to).page === a
}

// The recording whose picture moves: the one opened, or the one left.
function sharedRecording(from: string, to: string) {
  const a = routeFor(to)
  if (a.page === "recording") return a.id
  const b = routeFor(from)
  return b.page === "recording" ? b.id : undefined
}

function subscribe(cb: () => void) {
  install()
  listeners.add(cb)
  return () => {
    listeners.delete(cb)
  }
}

export function usePath() {
  return React.useSyncExternalStore(subscribe, () => current().pathname)
}

export function useSearch() {
  return React.useSyncExternalStore(subscribe, () => current().search)
}

export function useSearchParam(name: string): string | undefined {
  return new URLSearchParams(useSearch()).get(name) ?? undefined
}

export function navigate(to: string, opts: { replace?: boolean } = {}) {
  install()
  const before = current()
  const here = before.pathname + before.search
  if (to === here) return
  // An entry someone else replaced loses its key: give it back.
  if (entry()?.key !== currentKey)
    window.history.replaceState({ ...entry(), key: currentKey }, "")
  scrolls.set(currentKey, window.scrollY)
  if (opts.replace)
    window.history.replaceState({ ...entry(), key: currentKey }, "", to)
  else {
    currentKey = newKey()
    window.history.pushState({ key: currentKey, from: here } as Entry, "", to)
  }
  show(before, window.location.pathname, () => window.scrollTo(0, 0))
}

// goBack returns to href: with the browser's Back when this page was opened
// from there (its filters and scroll position come back too), else as a
// link.
export function goBack(href: string) {
  const from = entry()?.from
  const path = (u: string) => new URL(u, window.location.href).pathname
  if (from && path(from) === path(href)) window.history.back()
  else navigate(href)
}

// setSearchParams changes the current page's query string; empty values go.
export function setSearchParams(params: Record<string, string | undefined>) {
  const q = new URLSearchParams(window.location.search)
  for (const [k, v] of Object.entries(params)) {
    if (v) q.set(k, v)
    else q.delete(k)
  }
  const s = q.toString()
  navigate(window.location.pathname + (s ? `?${s}` : ""), { replace: true })
}

export function plainClick(e: React.MouseEvent) {
  return !(
    e.defaultPrevented ||
    e.button !== 0 ||
    e.metaKey ||
    e.ctrlKey ||
    e.shiftKey ||
    e.altKey
  )
}

// Link is an <a> that navigates without reloading; modified clicks (new
// tab, new window) stay the browser's.
export function Link({
  href,
  onClick,
  ...props
}: React.ComponentProps<"a"> & { href: string }) {
  return (
    <a
      href={href}
      onClick={(e) => {
        onClick?.(e)
        if (!plainClick(e)) return
        e.preventDefault()
        navigate(href)
      }}
      {...props}
    />
  )
}

export type Route =
  | { page: "library" }
  | { page: "recording"; id: string }
  | { page: "settings"; section: SettingsSection }
  | { page: "welcome"; step?: WelcomeStep }
  | { page: "missing" }

export const settingsSections = [
  "recording",
  "audio",
  "auto-zoom",
  "export",
  "transcripts",
  "uploads",
  "shortcuts",
  "storage",
  "about",
] as const
export type SettingsSection = (typeof settingsSections)[number]

// The first-run steps, in order: /welcome/<step> opens one.
export const welcomeSteps = [
  "screen",
  "microphone",
  "camera",
  "ffmpeg",
  "shortcut",
  "test",
] as const
export type WelcomeStep = (typeof welcomeSteps)[number]

export function routeFor(path: string): Route {
  const p = path.replace(/\/+$/, "") || "/"
  if (p === "/") return { page: "library" }
  if (p === "/welcome") return { page: "welcome" }
  const w = /^\/welcome\/([a-z]+)$/.exec(p)
  if (w && (welcomeSteps as readonly string[]).includes(w[1]))
    return { page: "welcome", step: w[1] as WelcomeStep }
  if (p === "/settings") return { page: "settings", section: "recording" }
  let m = /^\/settings\/([a-z-]+)$/.exec(p)
  if (m && (settingsSections as readonly string[]).includes(m[1]))
    return { page: "settings", section: m[1] as SettingsSection }
  m = /^\/recordings\/([^/]+)$/.exec(p)
  if (m) return { page: "recording", id: decodeURIComponent(m[1]) }
  return { page: "missing" }
}
