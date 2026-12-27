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

// Shortcuts are "cmd+shift+r" style: modifiers in the order cmd, shift, opt,
// ctrl, then one key (docs/api.md). shortcutKeys shows them the way macOS
// menus do, modifiers in the order ⌃⌥⇧⌘: "cmd+shift+r" → ["⇧", "⌘", "R"].
const modifiers = ["cmd", "shift", "opt", "ctrl"] as const
const glyph: Record<string, string> = {
  ctrl: "⌃",
  opt: "⌥",
  shift: "⇧",
  cmd: "⌘",
}
const glyphOrder = ["ctrl", "opt", "shift", "cmd"]

export function shortcutKeys(s: string): string[] {
  if (!s) return []
  const parts = s.split("+")
  const key = parts.pop() ?? ""
  const mods = glyphOrder.filter((m) => parts.includes(m)).map((m) => glyph[m])
  return [
    ...mods,
    key.length === 1 ? key.toUpperCase() : key[0].toUpperCase() + key.slice(1),
  ]
}

// The keys a global shortcut can use, by KeyboardEvent.code.
const codeKeys: Record<string, string> = {
  Space: "space",
  Minus: "-",
  Equal: "=",
  BracketLeft: "[",
  BracketRight: "]",
  Semicolon: ";",
  Quote: "'",
  Comma: ",",
  Period: ".",
  Slash: "/",
  Backslash: "\\",
  Backquote: "`",
}
function keyFor(code: string): string | null {
  if (/^Key[A-Z]$/.test(code)) return code.slice(3).toLowerCase()
  if (/^Digit[0-9]$/.test(code)) return code.slice(5)
  if (/^F([1-9]|1[0-2])$/.test(code)) return code.toLowerCase()
  return codeKeys[code] ?? null
}

// shortcutFrom turns a key press into "cmd+shift+r", or null when it has no
// ⌘, ⌥ or ⌃ (a global shortcut needs one), is a modifier alone, or uses a
// key the app can't register.
export function shortcutFrom(
  e: Pick<
    KeyboardEvent,
    "key" | "code" | "metaKey" | "shiftKey" | "altKey" | "ctrlKey"
  >
): string | null {
  if (!e.metaKey && !e.ctrlKey && !e.altKey) return null
  const key = keyFor(e.code)
  if (!key) return null
  const on = {
    cmd: e.metaKey,
    shift: e.shiftKey,
    opt: e.altKey,
    ctrl: e.ctrlKey,
  }
  return [...modifiers.filter((m) => on[m]), key].join("+")
}
