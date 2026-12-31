import * as React from "react"
import type { MotionProps } from "motion/react"

import type { Recording } from "@/lib/api"
import { isChangingPage, tokens } from "@/lib/motion"

// The cards come in one after another the first time the library shows them
// after the page loads; not when a page change brings the library (its own
// animation is enough), not on later updates.
let staggeredOnce = false

// useListMotion: how cards and rows come, move and go. The first ones may
// stagger in; later ones (a filter letting them through, a new recording)
// fade and rise in; the rest slide to their new places; a deleted or
// filtered-out one shrinks and fades away.
export function useListMotion(shown: Recording[] | undefined, view: string) {
  const [stagger, setStagger] = React.useState(
    () => !staggeredOnce && !isChangingPage()
  )
  // The ones that were there first, for the stagger's order.
  const [first, setFirst] = React.useState<ReadonlyMap<string, number> | null>(
    null
  )
  if (shown && !first) setFirst(new Map(shown.map((r, i) => [r.id, i])))
  // A switch between cards and list morphs: it doesn't stagger again.
  const [viewSeen, setViewSeen] = React.useState(view)
  if (view !== viewSeen) {
    setViewSeen(view)
    if (stagger) setStagger(false)
  }
  React.useEffect(() => {
    if (shown) staggeredOnce = true
  }, [shown])

  const t = tokens()
  const motionFor = (r: Recording): MotionProps => {
    const order = stagger ? first?.get(r.id) : undefined
    return {
      layout: "position",
      initial: { opacity: 0, y: 8 },
      animate: { opacity: 1, y: 0 },
      exit: {
        opacity: 0,
        scale: 0.94,
        transition: { duration: t.base, ease: t.easeIn },
      },
      transition: {
        duration: t.base,
        ease: t.easeOut,
        // 25 ms apart, the sixth and later together: it never drags.
        delay: order === undefined ? 0 : Math.min(order, 6) * 0.025,
        layout: { duration: t.slow, ease: t.easeOut },
      },
    }
  }
  return { stagger, motionFor }
}

const noIds: ReadonlySet<string> = new Set()

// useFresh: the recordings that appeared while the library was open (a new
// recording), for a short highlight.
export function useFresh(items: Recording[] | null | undefined) {
  const [prev, setPrev] = React.useState(items)
  const [fresh, setFresh] = React.useState<ReadonlySet<string>>(noIds)
  if (items !== prev) {
    setPrev(items)
    if (prev && items) {
      const had = new Set(prev.map((r) => r.id))
      const added = items.filter((r) => !had.has(r.id)).map((r) => r.id)
      if (added.length) setFresh(new Set([...fresh, ...added]))
    }
  }
  // The highlight plays once; after it, a remount (cards ↔ list) shows none.
  React.useEffect(() => {
    if (fresh.size === 0) return
    const t = setTimeout(() => setFresh(noIds), 2500)
    return () => clearTimeout(t)
  }, [fresh])
  return fresh
}
