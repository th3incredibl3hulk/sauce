# UI — Disabled

The `tasting/ui/` React frontend is **inactive**. The harness is CLI-only (see `README.md`).

## Why

The frontend (`vite.config.ts`) proxies API calls to a backend on `:8765`. That backend is not
implemented in this repository — it was planned but never built. Running `npm run dev` starts
Vite but the app immediately hits 502/ECONNREFUSED errors on every data fetch.

## What's here

The source code is kept in-tree so it can be revived without losing progress. Components include
a run timeline viewer, verdict cards, stratified score tables, and a preflight gate display.

## Re-enabling

When the `:8765` API server is implemented, lift the guard:

```bash
TASTING_UI_ENABLED=1 npm run dev
```

Or remove the `predev` / `prebuild` / `prepreview` hooks from `package.json` permanently.
