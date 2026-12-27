# MacRec web UI

The Library, Recording, Settings and Welcome pages, served by the app on
`http://127.0.0.1:7341` from `MacRec.app/Contents/Resources/web`. The API
they use is in [`docs/api.md`](../docs/api.md).

```bash
bun install
bun run dev          # Vite on :5173 and the mock API (dev/mock.ts) on :7399
MACREC_API=http://127.0.0.1:7341 bun run dev   # against a running DEBUG build
bun run typecheck && bun run lint && bun run test && bun run build
bun run screenshots  # docs/site/images/*.png, against the mock
```

`scripts/build.sh` builds this into the app. The mock's test video and
thumbnails come from `dev/make-media.sh` (needs ffmpeg; the output is
committed).
