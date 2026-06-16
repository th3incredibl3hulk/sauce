import "dotenv/config";
import { serve } from "@hono/node-server";
import { app } from "./app.js";
import { startQueue, stopQueue } from "./queue/boss.js";
import { handleGenerationJob } from "./queue/generate-worker.js";
import { handleCollibraImportJob } from "./queue/collibra-import-worker.js";
import {
  handleSourceImportJob,
  recoverStaleSourceImportJobs,
} from "./queue/source-import-worker.js";
import { ensureDocumentsTsVector } from "./db/init-search.js";
import { ensureKbVersions } from "./db/init-versions.js";

const port = Number(process.env.PORT) || 3000;

await ensureDocumentsTsVector();
await ensureKbVersions();
await recoverStaleSourceImportJobs();
await startQueue(handleGenerationJob, handleCollibraImportJob, handleSourceImportJob);

const server = serve({ fetch: app.fetch, port }, () => {
  console.log(`Server running at http://localhost:${port}`);
});

async function shutdown(signal: string) {
  console.log(`[shutdown] received ${signal}, stopping…`);
  server.close();
  await stopQueue();
  process.exit(0);
}

process.on("SIGINT", () => shutdown("SIGINT"));
process.on("SIGTERM", () => shutdown("SIGTERM"));
