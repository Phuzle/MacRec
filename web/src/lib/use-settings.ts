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
        if (before) putSettings(before)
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
