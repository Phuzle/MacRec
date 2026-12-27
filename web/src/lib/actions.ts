import { toast } from "sonner"

import { ApiError } from "@/lib/api"

export function errorText(e: unknown) {
  if (e instanceof ApiError)
    return { title: e.message, description: e.fix ?? undefined }
  if (e instanceof Error) return { title: e.message, description: undefined }
  return { title: String(e), description: undefined }
}

type Say<T> =
  string | ((v: T) => string | { title: string; description?: string } | null)

// run does an API call with feedback: a toast when it worked (if success
// says what to show) and one with the server's words when it did not.
export async function run<T>(
  fn: () => Promise<T>,
  msg: { success?: Say<T>; error: string }
): Promise<T | undefined> {
  try {
    const v = await fn()
    const s = typeof msg.success === "function" ? msg.success(v) : msg.success
    if (s) {
      if (typeof s === "string") toast.success(s)
      else toast.success(s.title, { description: s.description })
    }
    return v
  } catch (e) {
    const t = errorText(e)
    toast.error(msg.error, {
      description: t.description ? `${t.title} ${t.description}` : t.title,
    })
    return undefined
  }
}
