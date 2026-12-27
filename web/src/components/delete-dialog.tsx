import * as React from "react"

import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog"
import { Checkbox } from "@/components/ui/checkbox"
import type { Recording } from "@/lib/api"
import { destinationName } from "@/lib/use-recording-actions"

// DeleteDialog asks before a recording goes: the app deletes without asking
// (DELETE /api/library/:id), so the page does.
export function DeleteDialog({
  recording,
  open,
  onOpenChange,
  onConfirm,
}: {
  recording: Recording | null
  open: boolean
  onOpenChange: (open: boolean) => void
  onConfirm: (cloud: boolean) => void
}) {
  const [cloud, setCloud] = React.useState(false)
  const dests = recording
    ? (Object.keys(recording.links) as (keyof Recording["links"])[])
    : []
  const uploaded = dests.length > 0
  const onlyCloud = !!recording?.cloudOnly
  // Each time it opens, the choice starts over.
  const [wasOpen, setWasOpen] = React.useState(open)
  if (open !== wasOpen) {
    setWasOpen(open)
    if (open) setCloud(onlyCloud)
  }
  if (!recording) return null
  const where = dests.map(destinationName).join(" and ")
  return (
    <AlertDialog open={open} onOpenChange={onOpenChange}>
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle>Delete “{recording.title}”?</AlertDialogTitle>
          <AlertDialogDescription>
            {onlyCloud
              ? `It is only in ${where}: deleting it there removes it for good, and its link stops working.`
              : "Its files on this Mac go to the Trash."}
          </AlertDialogDescription>
        </AlertDialogHeader>
        {uploaded && !onlyCloud && (
          <label className="flex items-start gap-2.5 rounded-lg border p-3">
            <Checkbox
              checked={cloud}
              onCheckedChange={(v) => setCloud(v === true)}
              className="mt-0.5"
            />
            <span>
              <span className="font-medium">
                Also delete the copies in {where}
              </span>
              <span className="block text-muted-foreground">
                Links you shared stop working. This can't be undone.
              </span>
            </span>
          </label>
        )}
        <AlertDialogFooter>
          <AlertDialogCancel>Keep it</AlertDialogCancel>
          <AlertDialogAction
            variant="destructive"
            onClick={() => onConfirm(cloud)}
          >
            {cloud ? "Delete everywhere" : "Delete"}
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  )
}
