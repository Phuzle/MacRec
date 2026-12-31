// bun run screenshots: the web UI's pictures for the docs, light and dark,
// taken with Playwright against the mock API (dev/mock.ts), so they can be
// made again anywhere, CI included:
//
//	docs/site/images/{library,recording,settings-audio,settings-uploads,welcome}-{light,dark}.png
//
// It starts its own mock and Vite on spare ports. It uses Google Chrome when
// it is installed (it plays the H.264 test video), else Playwright's
// Chromium (`bunx playwright install chromium`). Each picture is 1280 wide
// (800 high, the recording page taller) at 2x and must stay under 3 MB.

import { mkdir, stat } from "node:fs/promises"
import { join, resolve } from "node:path"
import { chromium, type Browser, type Page } from "playwright"
import { createServer } from "vite"

const web = resolve(import.meta.dir, "..")
const out = resolve(web, "../docs/site/images")
const mockPort = 7398
const vitePort = 5175
const base = `http://localhost:${vitePort}`
const mockBase = `http://127.0.0.1:${mockPort}`
const maxBytes = 3 * 1024 * 1024
const ids = { uploaded: "7f3c2a10-0004-4000-8000-000000000004" }

type Theme = "light" | "dark"

async function waitFor(url: string, ms = 10_000) {
  const until = Date.now() + ms
  while (Date.now() < until) {
    try {
      const r = await fetch(url)
      if (r.ok || r.status < 500) return
    } catch {
      // not up yet
    }
    await Bun.sleep(100)
  }
  throw new Error(`${url} did not answer`)
}

async function mock(path: string) {
  const r = await fetch(`${mockBase}${path}`, { method: "POST" })
  if (!r.ok) throw new Error(`mock ${path}: ${r.status}`)
}

async function launch(): Promise<Browser> {
  if (Bun.env.SCREENSHOT_BROWSER !== "chromium") {
    try {
      return await chromium.launch({ channel: "chrome" })
    } catch {
      console.log("Google Chrome not found: using Playwright's Chromium.")
    }
  }
  return chromium.launch()
}

// settle waits for the page's pictures and fonts, then a moment for
// transitions.
async function settle(page: Page) {
  await page.waitForLoadState("networkidle").catch(() => {})
  await page.evaluate(async () => {
    await document.fonts.ready
    const pending = [...document.images].filter((i) => !i.complete)
    await Promise.all(
      pending.map(
        (i) =>
          new Promise((done) => {
            i.addEventListener("load", done, { once: true })
            i.addEventListener("error", done, { once: true })
          })
      )
    )
    // Entrances (cards, fades) finish first; the ones that loop (the
    // recording light, progress) never do, so they don't count.
    await Promise.all(
      document
        .getAnimations()
        .filter((a) => a.effect?.getComputedTiming().endTime !== Infinity)
        .map((a) => a.finished.catch(() => {}))
    )
  })
  await page.waitForTimeout(400)
}

const shots: {
  name: string
  scenario: "default" | "first-run"
  height?: number
  run: (page: Page) => Promise<void>
}[] = [
  {
    name: "library",
    scenario: "default",
    run: async (page) => {
      await page.goto(`${base}/`)
      await page.getByRole("article").first().waitFor()
      await settle(page)
    },
  },
  {
    name: "recording",
    scenario: "default",
    // Tall enough for the player, the trim and the uploads.
    height: 1180,
    run: async (page) => {
      await page.goto(`${base}/recordings/${ids.uploaded}`)
      await page.getByRole("slider", { name: "Trim start" }).waitFor()
      // The video's first frame and the filmstrip, if this browser plays H.264.
      await page
        .waitForFunction(
          () => {
            const v = document.querySelector("video")
            const frames = document.querySelectorAll(
              '[data-testid="trim-track"] img'
            )
            return !!v && v.readyState >= 2 && frames.length >= 10
          },
          null,
          { timeout: 8000 }
        )
        .catch(() =>
          console.log(
            "  (the video did not load in this browser: no filmstrip)"
          )
        )
      await page.evaluate(async () => {
        const v = document.querySelector("video")
        if (!v || v.readyState < 1) return
        const seeked = new Promise((done) =>
          v.addEventListener("seeked", done, { once: true })
        )
        v.currentTime = 41
        await Promise.race([
          seeked,
          new Promise((done) => setTimeout(done, 3000)),
        ])
      })
      await settle(page)
    },
  },
  {
    name: "settings-audio",
    scenario: "default",
    run: async (page) => {
      await page.goto(`${base}/settings/audio`)
      await page.getByRole("button", { name: "Test" }).click()
      // A level with some bars lit.
      await page
        .waitForFunction(
          () =>
            Number(
              document
                .querySelector('[role="meter"]')
                ?.getAttribute("aria-valuenow")
            ) > 45,
          null,
          { timeout: 8000 }
        )
        .catch(() => {})
      await page.mouse.move(0, 0)
      await settle(page)
    },
  },
  {
    name: "settings-uploads",
    scenario: "default",
    run: async (page) => {
      await page.goto(`${base}/settings/uploads`)
      await page.getByRole("button", { name: "Test S3" }).waitFor()
      await settle(page)
    },
  },
  {
    name: "welcome",
    scenario: "first-run",
    run: async (page) => {
      // Screen Recording is allowed already; the rest is to do.
      await fetch(`${mockBase}/api/permissions/screen/request`, {
        method: "POST",
      })
      await Bun.sleep(1700)
      await page.goto(`${base}/welcome`)
      await page.getByRole("heading", { name: "Welcome to MacRec" }).waitFor()
      await settle(page)
    },
  },
]

async function main() {
  await mkdir(out, { recursive: true })
  const mockProc = Bun.spawn(["bun", "dev/mock.ts"], {
    cwd: web,
    env: { ...Bun.env, MOCK_PORT: String(mockPort) },
    stdout: "ignore",
    stderr: "inherit",
  })
  process.env.MACREC_API = mockBase
  const vite = await createServer({
    root: web,
    configFile: join(web, "vite.config.ts"),
    logLevel: "error",
    server: { port: vitePort, strictPort: true },
  })
  let browser: Browser | undefined
  let failed = false
  try {
    await vite.listen()
    await waitFor(`${mockBase}/api/about`)
    browser = await launch()
    for (const theme of ["light", "dark"] as Theme[]) {
      const context = await browser.newContext({
        viewport: { width: 1280, height: 800 },
        deviceScaleFactor: 2,
        colorScheme: theme,
        reducedMotion: "reduce",
      })
      await context.addInitScript(
        (t) => localStorage.setItem("macrec-theme", t),
        theme
      )
      for (const shot of shots) {
        await mock(`/__mock/scenario?name=${shot.scenario}`)
        const page = await context.newPage()
        await page.setViewportSize({ width: 1280, height: shot.height ?? 800 })
        await shot.run(page)
        const file = join(out, `${shot.name}-${theme}.png`)
        await page.screenshot({ path: file })
        await page.close()
        const size = (await stat(file)).size
        const mb = (size / 1024 / 1024).toFixed(2)
        if (size > maxBytes) {
          failed = true
          console.error(`✗ ${shot.name}-${theme}.png is ${mb} MB, over 3 MB`)
        } else console.log(`✓ ${shot.name}-${theme}.png  ${mb} MB`)
      }
      await context.close()
    }
  } finally {
    await browser?.close()
    await vite.close()
    mockProc.kill()
  }
  if (failed) process.exit(1)
}

await main()
