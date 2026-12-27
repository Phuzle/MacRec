import { spawn, type ChildProcess } from "node:child_process"
import { resolve } from "node:path"
import tailwindcss from "@tailwindcss/vite"
import react from "@vitejs/plugin-react"
import { defineConfig, type Plugin } from "vite"

// `bun run dev` proxies /api, /media and /auth to the mock in dev/mock.ts,
// which it starts itself. MACREC_API=http://127.0.0.1:7341 proxies to a
// running app instead (a DEBUG build started with
// MACREC_DEV_ORIGIN=http://localhost:5173; sign in through
// http://localhost:5173/auth?t=<token> from the app's menu).
const mockPort = Number(process.env.MOCK_PORT ?? 7399)
const api = process.env.MACREC_API ?? `http://127.0.0.1:${mockPort}`

// startMock runs the mock beside the dev server while no MACREC_API is set.
function startMock(): Plugin {
  let child: ChildProcess | undefined
  return {
    name: "macrec-mock",
    apply: "serve",
    configureServer(server) {
      if (process.env.MACREC_API || process.env.VITEST) return
      child = spawn("bun", ["dev/mock.ts"], {
        cwd: import.meta.dirname,
        stdio: "inherit",
        env: { ...process.env, MOCK_PORT: String(mockPort) },
      })
      child.on("error", (e) =>
        server.config.logger.error(`mock: ${e.message} (is bun installed?)`)
      )
      server.httpServer?.on("close", () => child?.kill())
      process.on("exit", () => child?.kill())
    },
  }
}

const proxy = { target: api, changeOrigin: true }

export default defineConfig({
  plugins: [react(), tailwindcss(), startMock()],
  // One bundle, served from this Mac: its size is no matter.
  build: { chunkSizeWarningLimit: 1024 },
  server: {
    port: 5173,
    proxy: { "/api": proxy, "/media": proxy, "/auth": proxy },
  },
  preview: {
    proxy: { "/api": proxy, "/media": proxy, "/auth": proxy },
  },
  resolve: {
    alias: {
      "@": resolve(import.meta.dirname, "./src"),
    },
  },
})
