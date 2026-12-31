import * as React from "react"
import { flushSync } from "react-dom"

// Motion: the durations and easings live in index.css (--motion-*, --ease-*).
// This file holds what CSS can't do alone: page changes through the View
// Transitions API, the shared recording picture, and reduced motion.

// How to scroll something into view: smoothly, unless motion is reduced.
export function scrollBehavior(): ScrollBehavior {
  return prefersReducedMotion() ? "auto" : "smooth"
}

export function prefersReducedMotion() {
  return (
    typeof window !== "undefined" &&
    !!window.matchMedia?.("(prefers-reduced-motion: reduce)").matches
  )
}

type ViewTransition = { finished: Promise<void> }
type WithViewTransitions = Document & {
  startViewTransition?: (update: () => void) => ViewTransition
}

// The element that grows from the library's thumbnail into the player.
export const sharedMediaName = "recording-media"
// Named only while a page change runs, so that nothing else pays for them:
// a named element is its own stacking context and backdrop root.
const duringChange: [selector: string, name: string][] = [
  ["main[data-page]", "page"],
  ["header[data-top-nav]", "top-nav"],
]

// changePage shows a page change: the old page fades out, the new one fades
// in, and a recording's picture moves between the two pages when both show
// it. Without the View Transitions API, with reduced motion or in a hidden
// tab, the page just changes.
export function changePage(update: () => void, shared?: string) {
  const doc = document as WithViewTransitions
  if (!doc.startViewTransition || prefersReducedMotion() || doc.hidden) {
    update()
    return
  }
  const named: HTMLElement[] = []
  const name = (el: HTMLElement | null | undefined, n: string) => {
    if (!el) return
    el.style.viewTransitionName = n
    named.push(el)
  }
  const unname = () => {
    for (const el of named.splice(0)) el.style.viewTransitionName = ""
  }
  const nameAll = (media: HTMLElement | null) => {
    for (const [sel, n] of duringChange)
      name(document.querySelector<HTMLElement>(sel), n)
    name(media, sharedMediaName)
  }
  const from = shared ? sharedMedia(shared) : null
  nameAll(from)
  const t = doc.startViewTransition(() => {
    unname()
    changing = true
    try {
      flushSync(update)
    } finally {
      changing = false
    }
    // Only a pair moves; a picture on one side alone fades with its page.
    nameAll(from ? sharedMedia(shared!) : null)
  })
  t.finished.finally(unname)
}

// sharedMedia finds a recording's picture on the page (a card, a list row or
// the player) that is on screen.
function sharedMedia(id: string) {
  const vh = window.innerHeight
  for (const el of document.querySelectorAll<HTMLElement>(
    "[data-shared-media]"
  )) {
    if (el.dataset.sharedMedia !== id) continue
    const r = el.getBoundingClientRect()
    if (r.bottom > 0 && r.top < vh && r.width > 0) return el
  }
  return null
}

// useReveal: content that replaces a skeleton fades in; content that was
// there from the start just shows.
export function useReveal(ready: boolean) {
  const [waited] = React.useState(!ready)
  return ready && waited ? "motion-reveal" : undefined
}

// changingPage is true while changePage draws the new page: a page that
// arrives that way doesn't add its own entrance on top.
let changing = false
export function isChangingPage() {
  return changing
}

// morph swaps one layout for another (the library's cards and list): every
// recording picture on screen moves to its place in the new layout, the rest
// crossfades. Same fallbacks as changePage.
export function morph(update: () => void) {
  const doc = document as WithViewTransitions
  if (!doc.startViewTransition || prefersReducedMotion() || doc.hidden) {
    update()
    return
  }
  const named: HTMLElement[] = []
  const nameMedia = () => {
    // The header stays above pictures that move under it.
    const header = document.querySelector<HTMLElement>("header[data-top-nav]")
    if (header) {
      header.style.viewTransitionName = "top-nav"
      named.push(header)
    }
    for (const el of onScreenMedia()) {
      el.style.viewTransitionName = mediaName(el.dataset.sharedMedia!)
      named.push(el)
    }
  }
  const unname = () => {
    for (const el of named.splice(0)) el.style.viewTransitionName = ""
  }
  nameMedia()
  const t = doc.startViewTransition(() => {
    unname()
    flushSync(update)
    nameMedia()
  })
  t.finished.finally(unname)
}

// At most this many pictures move; the rest fade with the page.
const maxMorph = 40

function onScreenMedia() {
  const vh = window.innerHeight
  const out: HTMLElement[] = []
  const seen = new Set<string>()
  for (const el of document.querySelectorAll<HTMLElement>(
    "[data-shared-media]"
  )) {
    const id = el.dataset.sharedMedia!
    const r = el.getBoundingClientRect()
    if (seen.has(id) || r.bottom <= 0 || r.top >= vh || r.width === 0) continue
    seen.add(id)
    out.push(el)
    if (out.length === maxMorph) break
  }
  return out
}

// A view-transition-name is an identifier: keep letters, digits, - and _.
function mediaName(id: string) {
  return `media-${id.replace(/[^a-zA-Z0-9_-]/g, "_")}`
}

// The tokens from index.css for motion (the library), read once: seconds
// and cubic-bezier points. The fallbacks are the same values.
export const tokens = (() => {
  let cache: {
    exit: number
    fast: number
    base: number
    slow: number
    finish: number
    easeOut: [number, number, number, number]
    easeIn: [number, number, number, number]
    easeSpring: [number, number, number, number]
  } | null = null
  return () => {
    if (cache) return cache
    const css =
      typeof window === "undefined"
        ? null
        : getComputedStyle(document.documentElement)
    const ms = (name: string, fallback: number) => {
      const v = parseFloat(css?.getPropertyValue(name) ?? "")
      return (Number.isFinite(v) ? v : fallback) / 1000
    }
    const bezier = (
      name: string,
      fallback: [number, number, number, number]
    ): [number, number, number, number] => {
      const m = /cubic-bezier\(([^)]+)\)/.exec(
        css?.getPropertyValue(name) ?? ""
      )
      const p = m?.[1].split(",").map(Number)
      return p?.length === 4 && p.every(Number.isFinite)
        ? (p as [number, number, number, number])
        : fallback
    }
    cache = {
      exit: ms("--motion-exit", 120),
      fast: ms("--motion-fast", 150),
      base: ms("--motion-base", 250),
      slow: ms("--motion-slow", 300),
      finish: ms("--motion-finish", 900),
      easeOut: bezier("--ease-out", [0.22, 1, 0.36, 1]),
      easeIn: bezier("--ease-in", [0.55, 0, 1, 0.45]),
      easeSpring: bezier("--ease-spring", [0.34, 1.56, 0.64, 1]),
    }
    return cache
  }
})()
