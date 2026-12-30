import * as React from "react"

// A small router on the History API, as in ferrybox: the app serves
// index.html for every page path (docs/api.md, "Pages"), so these load
// directly too. Filters live in the query string, so links can be shared
// and Back works.

function subscribe(cb: () => void) {
  window.addEventListener("popstate", cb)
  return () => window.removeEventListener("popstate", cb)
}

export function usePath() {
  return React.useSyncExternalStore(subscribe, () => window.location.pathname)
}

export function useSearch() {
  return React.useSyncExternalStore(subscribe, () => window.location.search)
}

export function useSearchParam(name: string): string | undefined {
  return new URLSearchParams(useSearch()).get(name) ?? undefined
}

export function navigate(to: string, opts: { replace?: boolean } = {}) {
  const here = window.location.pathname + window.location.search
  if (to === here) return
  const samePage =
    new URL(to, window.location.href).pathname === window.location.pathname
  if (opts.replace) window.history.replaceState(null, "", to)
  else window.history.pushState(null, "", to)
  window.dispatchEvent(new PopStateEvent("popstate"))
  if (!samePage) window.scrollTo(0, 0)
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
  | { page: "welcome" }
  | { page: "missing" }

export const settingsSections = [
  "recording",
  "audio",
  "auto-zoom",
  "export",
  "transcripts",
  "uploads",
  "shortcuts",
  "agents",
  "storage",
  "about",
] as const
export type SettingsSection = (typeof settingsSections)[number]

export function routeFor(path: string): Route {
  const p = path.replace(/\/+$/, "") || "/"
  if (p === "/") return { page: "library" }
  if (p === "/welcome") return { page: "welcome" }
  if (p === "/settings") return { page: "settings", section: "recording" }
  let m = /^\/settings\/([a-z-]+)$/.exec(p)
  if (m && (settingsSections as readonly string[]).includes(m[1]))
    return { page: "settings", section: m[1] as SettingsSection }
  m = /^\/recordings\/([^/]+)$/.exec(p)
  if (m) return { page: "recording", id: decodeURIComponent(m[1]) }
  return { page: "missing" }
}
