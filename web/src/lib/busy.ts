import * as React from "react"

// A tab is "busy" while the person is in the middle of something: a dialog is
// open, a trim isn't saved, a title is being typed. "Open MacRec" in the menu
// bar then opens a new tab instead of taking this one over.

const holds = new Set<symbol>()
const listeners = new Set<() => void>()
const changed = () => listeners.forEach((l) => l())

// useBusy marks the tab busy while `active` is true.
export function useBusy(active: boolean) {
  React.useEffect(() => {
    if (!active) return
    const k = Symbol()
    holds.add(k)
    changed()
    return () => {
      holds.delete(k)
      changed()
    }
  }, [active])
}

function dialogOpen() {
  return (
    typeof document !== "undefined" &&
    document.querySelector('[role="dialog"], [role="alertdialog"]') !== null
  )
}

export function isBusy() {
  return holds.size > 0 || dialogOpen()
}

// watchBusy calls `report` with the busy state now and whenever it changes
// (a hold, or a dialog opening or closing). Returns a stop function.
export function watchBusy(report: (busy: boolean) => void) {
  let last: boolean | undefined
  const check = () => {
    const b = isBusy()
    if (b !== last) {
      last = b
      report(b)
    }
  }
  listeners.add(check)
  const mo =
    typeof MutationObserver !== "undefined" && typeof document !== "undefined"
      ? new MutationObserver(check)
      : undefined
  mo?.observe(document.body, { childList: true, subtree: true })
  check()
  return () => {
    listeners.delete(check)
    mo?.disconnect()
  }
}
