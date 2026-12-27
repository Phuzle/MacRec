// Numbers and dates in words.

// duration: 0:07, 4:07, 1:04:07 (the library's short form).
export function duration(seconds: number) {
  const t = Math.max(0, Math.floor(seconds))
  const h = Math.floor(t / 3600)
  const m = Math.floor((t % 3600) / 60)
  const s = t % 60
  const ss = String(s).padStart(2, "0")
  return h > 0 ? `${h}:${String(m).padStart(2, "0")}:${ss}` : `${m}:${ss}`
}

// clock: a position in the player, with tenths: 1:04.3.
export function clock(seconds: number) {
  const t = Math.max(0, seconds)
  const whole = Math.floor(t)
  const tenth = Math.floor((t - whole) * 10)
  return `${duration(whole)}.${tenth}`
}

const units = ["bytes", "KB", "MB", "GB", "TB"]
// bytes: 1000-based like Finder: 1.2 GB.
export function bytes(n: number) {
  if (!Number.isFinite(n) || n <= 0) return "0 bytes"
  let i = 0
  let v = n
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000
    i++
  }
  if (i === 0) return `${v} ${v === 1 ? "byte" : "bytes"}`
  return `${v >= 100 ? Math.round(v) : v.toFixed(1).replace(/\.0$/, "")} ${units[i]}`
}

// when: "Today 14:02", "Yesterday 09:10", "Mon 3 Dec", "3 Dec 2025".
export function when(iso: string, now = new Date()) {
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return ""
  const time = d.toLocaleTimeString(undefined, {
    hour: "2-digit",
    minute: "2-digit",
  })
  const day = (x: Date) =>
    new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime()
  const diff = Math.round((day(now) - day(d)) / 86_400_000)
  if (diff === 0) return `Today ${time}`
  if (diff === 1) return `Yesterday ${time}`
  if (diff > 1 && diff < 7)
    return d.toLocaleDateString(undefined, {
      weekday: "short",
      day: "numeric",
      month: "short",
    })
  if (d.getFullYear() === now.getFullYear())
    return d.toLocaleDateString(undefined, { day: "numeric", month: "short" })
  return d.toLocaleDateString(undefined, {
    day: "numeric",
    month: "short",
    year: "numeric",
  })
}

export function plural(n: number, one: string, many = `${one}s`) {
  return `${n} ${n === 1 ? one : many}`
}

// shortcutKeys: "cmd+shift+r" → ["⌘", "⇧", "R"].
const glyph: Record<string, string> = {
  cmd: "⌘",
  shift: "⇧",
  opt: "⌥",
  ctrl: "⌃",
}
export function shortcutKeys(s: string): string[] {
  if (!s) return []
  return s
    .split("+")
    .map(
      (k) =>
        glyph[k] ??
        (k.length === 1 ? k.toUpperCase() : k[0].toUpperCase() + k.slice(1))
    )
}

// shortcutFrom turns a key press into "cmd+shift+r", or null when it has no
// modifier (a global shortcut needs one) or is a modifier alone.
export function shortcutFrom(
  e: Pick<
    KeyboardEvent,
    "key" | "code" | "metaKey" | "shiftKey" | "altKey" | "ctrlKey"
  >
): string | null {
  if (["Meta", "Shift", "Alt", "Control"].includes(e.key)) return null
  if (!e.metaKey && !e.ctrlKey && !e.altKey) return null
  let key = e.code.startsWith("Key")
    ? e.code.slice(3).toLowerCase()
    : e.code.startsWith("Digit")
      ? e.code.slice(5)
      : e.key.toLowerCase()
  if (key === " ") key = "space"
  const mods = [
    e.metaKey && "cmd",
    e.shiftKey && "shift",
    e.altKey && "opt",
    e.ctrlKey && "ctrl",
  ].filter(Boolean)
  return [...mods, key].join("+")
}
