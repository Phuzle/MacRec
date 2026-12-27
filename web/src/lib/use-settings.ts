import * as React from "react"
import { toast } from "sonner"

import { api, type Settings, type SettingsPatch } from "@/lib/api"
import { errorText } from "@/lib/actions"
import { useLive } from "@/lib/use-live"

// useSettings gives the settings and a patch that shows the change at once,
// saves it, and puts it back with a toast if the app refuses it.
export function useSettings() {
  const { settings, putSettings } = useLive()
  const latest = React.useRef(settings)
  React.useLayoutEffect(() => {
    latest.current = settings
  })
  const patch = React.useCallback(
    async (p: SettingsPatch, opts: { success?: string } = {}) => {
      const before = latest.current
      if (before) putSettings({ ...before, ...p } as Settings)
      try {
        const next = await api.patchSettings(p)
        putSettings(next)
        if (opts.success) toast.success(opts.success)
        return true
      } catch (e) {
        // Put back only what this patch changed: another change saved in the
        // meantime stays. Then read the settings again to be sure.
        const now = latest.current
        if (before && now) {
          const undo = Object.fromEntries(
            Object.keys(p).map((k) => [k, before[k as keyof Settings]])
          )
          putSettings({ ...now, ...undo } as Settings)
        }
        api.settings().then(putSettings, () => {})
        const t = errorText(e)
        toast.error("Could not save that setting", {
          description: t.description ? `${t.title} ${t.description}` : t.title,
        })
        return false
      }
    },
    [putSettings]
  )
  return { settings, patch }
}
