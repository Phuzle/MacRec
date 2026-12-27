import * as React from "react"
import { toast } from "sonner"

import {
  api,
  type Destination,
  type ExportProfile,
  type Recording,
} from "@/lib/api"
import { run } from "@/lib/actions"
import { useLive } from "@/lib/use-live"

const destName: Record<Destination, string> = {
  s3: "S3",
  drive: "Google Drive",
}
export function destinationName(d: Destination) {
  return destName[d]
}

// copyText puts text on the clipboard; where the browser refuses, the app
// copies it instead (POST .../copy-link).
export async function copyText(
  text: string,
  fallback?: () => Promise<unknown>
) {
  try {
    await navigator.clipboard.writeText(text)
  } catch {
    if (!fallback) throw new Error("The browser did not allow copying.")
    await fallback()
  }
}

// useRecordingActions: what can be done to a recording, each with feedback
// within a moment (a toast), and the answer put into the list at once.
export function useRecordingActions() {
  const { put, items } = useLive()
  // The list as it is now, for undoing a failed change: putting back the
  // whole old recording would also undo newer status and progress.
  const current = React.useRef(items)
  React.useLayoutEffect(() => {
    current.current = items
  })
  const undo = React.useCallback(
    (r: Recording, field: Partial<Recording>) => {
      const now = current.current?.find((x) => x.id === r.id) ?? r
      put({ ...now, ...field })
    },
    [put]
  )
  return React.useMemo(
    () => ({
      copyLink: async (r: Recording) => {
        if (!r.shareLink) return
        const link = r.shareLink
        await run(() => copyText(link, () => api.copyLink(r.id)), {
          success: "Link copied",
          error: "Could not copy the link",
        })
      },
      reveal: (r: Recording) =>
        run(() => api.reveal(r.id), {
          success: "Shown in Finder",
          error: "Could not show it in Finder",
        }),
      process: async (
        r: Recording,
        opts: { skipRnnoise?: boolean; profile?: ExportProfile } = {}
      ) => {
        const v = await run(() => api.process(r.id, opts), {
          success: opts.skipRnnoise
            ? "Exporting again, without RNNoise"
            : r.hasFinal
              ? "Exporting again"
              : "Exporting",
          error: "Could not start the export",
        })
        if (v) put(v)
      },
      upload: async (r: Recording, destinations?: Destination[]) => {
        const v = await run(() => api.upload(r.id, destinations), {
          success:
            destinations?.length === 1
              ? `Uploading to ${destName[destinations[0]]}`
              : "Uploading",
          error: "Could not start the upload",
        })
        if (v) put(v)
      },
      download: async (r: Recording) => {
        const v = await run(() => api.download(r.id), {
          success: "Downloading to this Mac",
          error: "Could not start the download",
        })
        if (v) put(v)
      },
      cancel: async (r: Recording) => {
        const v = await run(() => api.cancelJob(r.id), {
          success: "Stopped",
          error: "Could not stop it",
        })
        if (v) put(v)
      },
      star: async (r: Recording) => {
        put({ ...r, starred: !r.starred })
        const v = await run(
          () => api.patchRecording(r.id, { starred: !r.starred }),
          {
            error: r.starred
              ? "Could not remove the star"
              : "Could not star it",
          }
        )
        if (v) put(v)
        else undo(r, { starred: r.starred })
      },
      rename: async (r: Recording, title: string) => {
        const t = title.trim()
        if (!t || t === r.title) return
        put({ ...r, title: t })
        const v = await run(() => api.patchRecording(r.id, { title: t }), {
          success: "Renamed",
          error: "Could not rename it",
        })
        if (v) put(v)
        else undo(r, { title: r.title })
      },
      deleteCloud: async (r: Recording) => {
        const v = await run(() => api.deleteCloud(r.id), {
          success: "Deleted the uploaded copies",
          error: "Could not delete the uploaded copies",
        })
        if (v) put(v)
      },
      remove: async (r: Recording, cloud: boolean) => {
        const ok = await run(
          () => api.remove(r.id, { cloud }).then(() => true),
          { error: "Could not delete it" }
        )
        if (ok) {
          toast.success(
            cloud ? "Deleted, with its uploaded copies" : "Deleted",
            { description: r.title }
          )
        }
        return !!ok
      },
    }),
    [put, undo]
  )
}
