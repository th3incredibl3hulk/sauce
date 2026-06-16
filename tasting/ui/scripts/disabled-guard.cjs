#!/usr/bin/env node
/**
 * disabled-guard.cjs
 *
 * Guard script run as a pre-hook before `npm run dev`, `npm run build`, and
 * `npm run preview`. The tasting harness is CLI-only; the UI has no backend
 * to talk to and will not function. This guard surfaces that fact immediately
 * rather than leaving the developer confused by a silently broken app.
 *
 * To override (e.g. when wiring up the backend):
 *   TASTING_UI_ENABLED=1 npm run dev
 */

if (process.env.TASTING_UI_ENABLED === "1") {
  process.exit(0);
}

const msg = [
  "",
  "  ╔══════════════════════════════════════════════════════════════╗",
  "  ║  tasting UI is disabled                                      ║",
  "  ║                                                              ║",
  "  ║  This harness is CLI-only. The React frontend has no         ║",
  "  ║  backend to talk to (the :8765 server is not implemented).   ║",
  "  ║                                                              ║",
  "  ║  See tasting/ui/DISABLED.md for details.                     ║",
  "  ║                                                              ║",
  "  ║  To override:  TASTING_UI_ENABLED=1 npm run dev              ║",
  "  ╚══════════════════════════════════════════════════════════════╝",
  "",
].join("\n");

process.stderr.write(msg + "\n");
process.exit(1);
