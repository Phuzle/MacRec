import { afterEach, describe, expect, it, vi } from "vitest"

import {
  api,
  ApiError,
  playable,
  request,
  setFetch,
  setSignedOutHandler,
} from "@/lib/api"
import { rec } from "./fixtures"

function respond(status: number, body?: unknown) {
  const fn = vi.fn(
    async (_url: string, _init?: RequestInit) =>
      new Response(
        body === undefined
          ? null
          : typeof body === "string"
            ? body
            : JSON.stringify(body),
        { status }
      )
  )
  setFetch(fn)
  return fn
}

afterEach(() => setSignedOutHandler(undefined))

describe("request", () => {
  it("sends JSON and reads JSON", async () => {
    const f = respond(200, { phase: "idle" })
    const v = await request<{ phase: string }>("POST", "/api/record/start", {
      mode: "window",
    })
    expect(v.phase).toBe("idle")
    const [url, init] = f.mock.calls[0]
    expect(url).toBe("/api/record/start")
    expect(init?.method).toBe("POST")
    expect(init?.body).toBe(JSON.stringify({ mode: "window" }))
    expect((init?.headers as Record<string, string>)["Content-Type"]).toBe(
      "application/json"
    )
    expect(init?.credentials).toBe("same-origin")
  })

  it("sends no body or content type on GET", async () => {
    const f = respond(200, { items: [] })
    await api.library()
    const init = f.mock.calls[0][1]
    expect(init?.body).toBeUndefined()
    expect(
      (init?.headers as Record<string, string>)["Content-Type"]
    ).toBeUndefined()
  })

  it("turns the error body into an ApiError with its fix", async () => {
    respond(409, {
      error: {
        code: "busy",
        message: "Already exporting.",
        fix: "Wait for it.",
      },
    })
    const e = await api.process("x").catch((e: unknown) => e)
    expect(e).toBeInstanceOf(ApiError)
    expect(e).toMatchObject({
      status: 409,
      code: "busy",
      message: "Already exporting.",
      fix: "Wait for it.",
    })
  })

  it("copes with an error that is not JSON", async () => {
    respond(502, "Bad gateway")
    await expect(api.about()).rejects.toMatchObject({
      status: 502,
      code: "internal",
    })
    respond(404, "Not found")
    await expect(api.about()).rejects.toMatchObject({
      status: 404,
      code: "not_found",
    })
  })

  it("calls the signed-out handler on 401", async () => {
    const out = vi.fn()
    setSignedOutHandler(out)
    respond(401, {
      error: {
        code: "unauthorized",
        message: "Open MacRec from the menu bar to sign in.",
        fix: null,
      },
    })
    await expect(api.state()).rejects.toMatchObject({ code: "unauthorized" })
    expect(out).toHaveBeenCalledOnce()
  })

  it("answers 204 with undefined", async () => {
    const f = respond(204)
    await expect(api.remove("a b", { cloud: true })).resolves.toBeUndefined()
    expect(f.mock.calls[0][0]).toBe("/api/library/a%20b?cloud=1")
    expect(f.mock.calls[0][1]?.method).toBe("DELETE")
  })

  it("says when the app is not answering", async () => {
    setFetch(async () => {
      throw new TypeError("Failed to fetch")
    })
    await expect(api.settings()).rejects.toMatchObject({
      status: 0,
      code: "network",
    })
  })
})

describe("routes", () => {
  it("uses the contract's paths", async () => {
    const f = respond(200, {})
    await api.process("id1", { skipRnnoise: true, profile: "web" })
    await api.upload("id1", ["s3"])
    await api.patchSettings({ fps: 30 })
    await api.requestPermission("microphone")
    await api.test("drive")
    await api.setS3Secret("")
    const calls = f.mock.calls.map(
      ([u, i]) => `${i?.method} ${u} ${i?.body ?? ""}`
    )
    expect(calls).toEqual([
      `POST /api/library/id1/process {"skipRnnoise":true,"profile":"web"}`,
      `POST /api/library/id1/upload {"destinations":["s3"]}`,
      `PATCH /api/settings {"fps":30}`,
      "POST /api/permissions/microphone/request ",
      "POST /api/test/drive ",
      `PUT /api/secrets/s3 {"secret":""}`,
    ])
  })
})

describe("playable", () => {
  it("prefers the export, then the raw capture, then the stream", () => {
    expect(playable(rec())).toBe("/media/r1/final")
    expect(
      playable(
        rec({
          media: {
            final: null,
            raw: "/media/r1/raw",
            stream: null,
            thumb: null,
            log: null,
            captions: null,
          },
        })
      )
    ).toBe("/media/r1/raw")
    expect(
      playable(
        rec({
          media: {
            final: null,
            raw: null,
            stream: "/media/r1/stream",
            thumb: null,
            log: null,
            captions: null,
          },
        })
      )
    ).toBe("/media/r1/stream")
  })
})
