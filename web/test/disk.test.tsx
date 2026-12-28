import { render, screen, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { describe, expect, it, vi } from "vitest"

import { FreeUpSpace } from "@/components/free-up-space"
import { RecordingBar } from "@/components/recording-bar"
import { StorageSummary } from "@/components/storage-summary"
import { setFetch, type CleanupOffer, type Disk } from "@/lib/api"
import { diskText, diskTone } from "@/lib/disk"
import { recorder } from "./fixtures"

const disk = (over: Partial<Disk> = {}): Disk => ({
  freeBytes: 3e9,
  reserveBytes: 1e9,
  level: "low",
  minutesLeft: 12,
  ...over,
})

describe("disk words", () => {
  it("says how long the space lasts", () => {
    expect(diskText(disk(), true)).toBe("About 12 minutes of space left")
    expect(diskText(disk())).toBe(
      "About 12 minutes of space left at this display's rate"
    )
    expect(diskText(disk({ minutesLeft: 0, level: "full" }))).toBe(
      "Not enough space to record"
    )
    expect(diskText(disk({ minutesLeft: null }))).toBe("3 GB free")
    expect(diskText(disk({ level: "ok", minutesLeft: null }))).toBeNull()
  })
  it("picks a tone by level", () => {
    expect(diskTone(disk({ level: "ok" }))).toBeNull()
    expect(diskTone(disk())).toBe("warn")
    expect(diskTone(disk({ level: "veryLow" }))).toBe("bad")
    expect(diskTone(null)).toBeNull()
  })
})

describe("warnings", () => {
  it("shows the time left while recording", () => {
    render(
      <RecordingBar
        state={recorder({
          phase: "recording",
          elapsedText: "41:10",
          storage: disk({ level: "veryLow", minutesLeft: 3 }),
        })}
        mic={0}
      />
    )
    expect(screen.getByRole("status")).toHaveTextContent(
      "About 3 minutes of space left. MacRec stops and saves before it's full"
    )
  })
  it("says when the export waits for the Mac", () => {
    render(
      <RecordingBar
        state={recorder({
          phase: "recording",
          liveExport: {
            status: "waiting",
            text: "Export waiting (the Mac is busy)",
            doneSeconds: 48,
          },
        })}
        mic={0}
      />
    )
    expect(
      screen.getByText("Export waiting (the Mac is busy)")
    ).toBeInTheDocument()
  })
  it("says nothing when there's room", () => {
    render(
      <RecordingBar
        state={recorder({ phase: "recording", storage: disk({ level: "ok" }) })}
        mic={0}
      />
    )
    expect(screen.queryByRole("status")).toBeNull()
  })
  it("links to Free up space from the storage summary", () => {
    render(
      <StorageSummary
        storage={{
          local: { usedBytes: 2e9, freeBytes: 3e9, count: 2, disk: disk() },
          drive: null,
          s3: null,
          errors: {},
        }}
      />
    )
    expect(screen.getByRole("link", { name: "Free up space" })).toHaveAttribute(
      "href",
      "/settings/storage?free=1"
    )
  })
})

describe("free up space", () => {
  const offer = (over: Partial<CleanupOffer> = {}): CleanupOffer => ({
    uploaded: [
      {
        id: "u1",
        title: "Standup",
        bytes: 2e9,
        createdAt: "2026-12-01T10:00:00Z",
      },
    ],
    raws: [
      {
        id: "r1",
        title: "Demo",
        bytes: 5e8,
        createdAt: "2026-12-02T10:00:00Z",
      },
    ],
    driveCopies: [],
    temp: { bytes: 1e8, count: 2 },
    freedBytes: null,
    freedDriveBytes: null,
    ...over,
  })

  it("deletes only what was ticked, after asking", async () => {
    const posts: unknown[] = []
    setFetch(
      vi.fn(async (url: string, init?: RequestInit) => {
        if (url === "/api/storage/cleanup" && init?.method === "POST") {
          posts.push(JSON.parse(String(init.body)))
          return new Response(
            JSON.stringify(offer({ uploaded: [], freedBytes: 2e9 }))
          )
        }
        return new Response(JSON.stringify(offer()))
      }) as unknown as typeof fetch
    )
    const user = userEvent.setup()
    render(<FreeUpSpace />)
    const del = await screen.findByRole("button", { name: "Delete selected" })
    expect(del).toBeDisabled()
    await user.click(screen.getByRole("checkbox", { name: "Standup" }))
    expect(screen.getByText("2 GB selected")).toBeInTheDocument()
    await user.click(del)
    expect(posts).toHaveLength(0)
    await user.click(await screen.findByRole("button", { name: "Delete" }))
    await waitFor(() => expect(posts).toHaveLength(1))
    expect(posts[0]).toEqual({
      deleteLocal: ["u1"],
      deleteRaw: [],
      deleteDrive: [],
      temp: false,
    })
  })

  it("reloads after a delete that partly failed, keeping picks still offered", async () => {
    let calls = 0
    setFetch(
      vi.fn(async (_url: string, init?: RequestInit) => {
        calls++
        if (init?.method === "POST")
          return new Response(
            JSON.stringify({
              error: {
                code: "internal",
                message: "Some Drive copies couldn't be deleted",
                fix: null,
              },
            }),
            { status: 500 }
          )
        // After the POST, u1's local copy is gone from the offer.
        return new Response(
          JSON.stringify(calls > 2 ? offer({ uploaded: [] }) : offer())
        )
      }) as unknown as typeof fetch
    )
    const user = userEvent.setup()
    render(<FreeUpSpace />)
    await user.click(await screen.findByRole("checkbox", { name: "Standup" }))
    await user.click(screen.getByRole("button", { name: "Delete selected" }))
    await user.click(await screen.findByRole("button", { name: "Delete" }))
    await waitFor(() => expect(calls).toBe(3))
    await waitFor(() =>
      expect(
        screen.getByRole("button", { name: "Delete selected" })
      ).toBeDisabled()
    )
  })

  it("never deletes the local copy and the Drive copy of one recording", async () => {
    const posts: unknown[] = []
    setFetch(
      vi.fn(async (_url: string, init?: RequestInit) => {
        if (init?.method === "POST") posts.push(JSON.parse(String(init.body)))
        return new Response(
          JSON.stringify(
            offer({
              driveCopies: [
                {
                  id: "u1",
                  title: "Standup",
                  bytes: 1.5e9,
                  createdAt: "2026-12-01T10:00:00Z",
                },
              ],
              freedDriveBytes: 1.5e9,
            })
          )
        )
      }) as unknown as typeof fetch
    )
    const user = userEvent.setup()
    render(<FreeUpSpace />)
    await screen.findByText("Google Drive copies of recordings on this Mac")
    const [localBox, driveBox] = screen.getAllByRole("checkbox", {
      name: "Standup",
    })
    await user.click(driveBox)
    expect(screen.getByText("1.5 GB in Google Drive")).toBeInTheDocument()
    await user.click(localBox)
    expect(driveBox).not.toBeChecked()
    await user.click(driveBox)
    expect(localBox).not.toBeChecked()
    await user.click(screen.getByRole("button", { name: "Delete selected" }))
    expect(
      await screen.findByText("Delete 1.5 GB from Google Drive?")
    ).toBeInTheDocument()
    await user.click(screen.getByRole("button", { name: "Delete" }))
    await waitFor(() => expect(posts).toHaveLength(1))
    expect(posts[0]).toMatchObject({ deleteLocal: [], deleteDrive: ["u1"] })
  })

  it("marks a full Google Drive", () => {
    render(
      <StorageSummary
        storage={{
          local: { usedBytes: 2e9, freeBytes: 300e9, count: 2, disk: null },
          drive: {
            usedBytes: 14.6e9,
            limitBytes: 15e9,
            appBytes: 3e9,
            appCount: 4,
            level: "full",
            typicalBytes: 1e9,
          },
          s3: null,
          errors: {},
        }}
      />
    )
    expect(
      screen.getByText(/full: the next recording won't fit/)
    ).toBeInTheDocument()
    expect(
      screen.getByRole("link", { name: "Free up space" })
    ).toBeInTheDocument()
  })
})
