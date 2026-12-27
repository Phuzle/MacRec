import * as React from "react"
import { ExternalLinkIcon } from "lucide-react"

import { Button } from "@/components/ui/button"
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog"
import { Spinner } from "@/components/ui/spinner"

// LogDialog shows a recording's whole ffmpeg log (process.log), with the
// lines that matter marked.
export function LogDialog({
  url,
  title,
  open,
  onOpenChange,
}: {
  url: string | null
  title: string
  open: boolean
  onOpenChange: (o: boolean) => void
}) {
  // The answer is kept with the open it belongs to; a new open reads again.
  const [opened, setOpened] = React.useState(0)
  const [wasOpen, setWasOpen] = React.useState(false)
  if (open !== wasOpen) {
    setWasOpen(open)
    if (open) setOpened((n) => n + 1)
  }
  const [got, setGot] = React.useState<{
    n: number
    text?: string
    error?: string
  }>({ n: 0 })
  React.useEffect(() => {
    if (!open || !url) return
    let live = true
    fetch(url, { credentials: "same-origin" })
      .then((r) =>
        r.ok
          ? r.text()
          : Promise.reject(new Error(`MacRec answered ${r.status}.`))
      )
      .then(
        (t) => live && setGot({ n: opened, text: t }),
        (e: Error) => live && setGot({ n: opened, error: e.message })
      )
    return () => {
      live = false
    }
  }, [open, url, opened])
  const text = got.n === opened ? got.text : undefined
  const error = got.n === opened ? got.error : undefined
  const pre = React.useRef<HTMLPreElement>(null)
  React.useEffect(() => {
    if (text && pre.current) pre.current.scrollTop = pre.current.scrollHeight
  }, [text])
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-3xl">
        <DialogHeader>
          <DialogTitle>Processing log</DialogTitle>
          <DialogDescription>
            {title}: ffmpeg's whole output. The error is near the end.
          </DialogDescription>
        </DialogHeader>
        <pre
          ref={pre}
          className="max-h-[60vh] min-h-40 overflow-auto rounded-lg bg-muted p-3 font-mono text-xs leading-relaxed whitespace-pre-wrap"
          aria-label="Log"
        >
          {error ? (
            <span className="text-bad-text">{error}</span>
          ) : text === undefined ? (
            <Spinner />
          ) : (
            text.split("\n").map((line, i) => (
              <span
                key={i}
                className={
                  /error|failed|nan|invalid/i.test(line)
                    ? "text-bad-text"
                    : undefined
                }
              >
                {line}
                {"\n"}
              </span>
            ))
          )}
        </pre>
        <DialogFooter>
          {url && (
            <Button variant="outline" asChild>
              <a href={url} target="_blank" rel="noreferrer">
                <ExternalLinkIcon />
                Open as text
              </a>
            </Button>
          )}
          <Button onClick={() => onOpenChange(false)}>Close</Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
