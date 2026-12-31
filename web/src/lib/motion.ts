import * as React from "react"
import { flushSync } from "react-dom"

// Motion: the durations and easings live in index.css (--motion-*, --ease-*).
// This file holds what CSS can't do alone: page changes through the View
// Transitions API, the shared recording picture, and reduced motion.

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
    flushSync(update)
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
