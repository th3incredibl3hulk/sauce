import { and, eq, sql } from "drizzle-orm";
import { db } from "../db/index.js";
import {
  integrationSources,
  projectKbItems,
  sourceImportJobs,
} from "../db/schema.js";
import {
  runCollibraImport,
  runConfluenceImport,
  type ImportResult,
} from "../services/kb-upload.js";
import { abortLocalJob, type SourceImportJobData } from "./boss.js";

const CANCEL_POLL_MS = 2000;

async function isCancelRequested(jobId: string): Promise<boolean> {
  const [row] = await db
    .select({ cancelRequested: sourceImportJobs.cancelRequested })
    .from(sourceImportJobs)
    .where(eq(sourceImportJobs.id, jobId));
  return row?.cancelRequested ?? false;
}

async function setProgress(
  jobId: string,
  progress: number,
  stage: string,
  docsCreated: number,
  docsSkipped: number
) {
  await db
    .update(sourceImportJobs)
    .set({
      progress,
      progressStage: stage,
      docsCreated,
      docsSkipped,
    })
    .where(eq(sourceImportJobs.id, jobId));
}

export async function handleSourceImportJob(
  data: SourceImportJobData,
  signal: AbortSignal
) {
  const { jobId, sourceId } = data;
  console.log(`[source-import] starting job ${jobId} for source ${sourceId}`);

  const [source] = await db
    .select()
    .from(integrationSources)
    .where(eq(integrationSources.id, sourceId));
  if (!source) {
    await db
      .update(sourceImportJobs)
      .set({
        status: "failed",
        errorMessage: "source not found",
        finishedAt: new Date(),
      })
      .where(eq(sourceImportJobs.id, jobId));
    return;
  }

  await db
    .update(sourceImportJobs)
    .set({
      status: "running",
      startedAt: new Date(),
      progress: 1,
      progressStage: "starting",
      cancelRequested: false,
      errorMessage: null,
    })
    .where(eq(sourceImportJobs.id, jobId));

  const cancelPoll = setInterval(async () => {
    try {
      if (await isCancelRequested(jobId)) {
        clearInterval(cancelPoll);
        abortLocalJob(jobId);
      }
    } catch (err) {
      console.error("[source-import] cancel poll error:", err);
    }
  }, CANCEL_POLL_MS);

  const onProgress = async (e: {
    progress: number;
    stage: string;
    docsCreated: number;
    docsSkipped: number;
  }) => {
    await setProgress(jobId, e.progress, e.stage, e.docsCreated, e.docsSkipped);
  };
  const cancelCheck = () => isCancelRequested(jobId);

  try {
    let result: ImportResult;
    const ref = (source.externalRef ?? {}) as Record<string, unknown>;

    if (source.kind === "confluence_page") {
      result = await runConfluenceImport({
        projectId: source.projectId,
        sourceId: source.id,
        rootPageId: String(ref.rootPageId ?? ""),
        includeChildren: ref.includeChildren !== false,
        signal,
        isCancelRequested: cancelCheck,
        onProgress,
      });
    } else if (
      source.kind === "collibra_glossary" ||
      source.kind === "collibra_data_product"
    ) {
      const kind = source.kind === "collibra_glossary" ? "glossary" : "data_product";
      result = await runCollibraImport({
        projectId: source.projectId,
        sourceId: source.id,
        kind,
        domainId: String(ref.domainId ?? ""),
        domainName: String(ref.domainName ?? source.displayName ?? ""),
        assetIds: Array.isArray(ref.assetIds) ? (ref.assetIds as string[]) : null,
        signal,
        isCancelRequested: cancelCheck,
        onProgress,
      });
    } else {
      throw new Error(`unsupported source kind: ${source.kind}`);
    }

    if (signal.aborted || (await isCancelRequested(jobId))) {
      await db
        .update(sourceImportJobs)
        .set({
          status: "cancelled",
          progressStage: "cancelled",
          finishedAt: new Date(),
          docsCreated: result.docsCreated,
          docsSkipped: result.docsSkipped,
          docsUpdated: result.docsUpdated,
        })
        .where(eq(sourceImportJobs.id, jobId));
      return;
    }

    // Recompute itemCount from the authoritative projectKbItems table.
    const [{ count }] = await db
      .select({ count: sql<number>`count(*)::int` })
      .from(projectKbItems)
      .where(eq(projectKbItems.sourceId, source.id));

    await db
      .update(integrationSources)
      .set({
        lastSyncAt: new Date(),
        lastSyncJobId: jobId,
        itemCount: count ?? 0,
        updatedAt: new Date(),
      })
      .where(eq(integrationSources.id, source.id));

    await db
      .update(sourceImportJobs)
      .set({
        status: "completed",
        progress: 100,
        progressStage: "done",
        finishedAt: new Date(),
        docsCreated: result.docsCreated,
        docsSkipped: result.docsSkipped,
        docsUpdated: result.docsUpdated,
      })
      .where(eq(sourceImportJobs.id, jobId));

    console.log(
      `[source-import] job ${jobId} completed — created=${result.docsCreated} skipped=${result.docsSkipped}`
    );
  } catch (err) {
    if (signal.aborted) {
      await db
        .update(sourceImportJobs)
        .set({
          status: "cancelled",
          progressStage: "cancelled",
          finishedAt: new Date(),
        })
        .where(eq(sourceImportJobs.id, jobId));
      return;
    }
    const message = err instanceof Error ? err.message : String(err);
    console.error(`[source-import] job ${jobId} failed:`, err);
    await db
      .update(sourceImportJobs)
      .set({
        status: "failed",
        errorMessage: message,
        progressStage: "failed",
        finishedAt: new Date(),
      })
      .where(eq(sourceImportJobs.id, jobId));
  } finally {
    clearInterval(cancelPoll);
  }
}

// Startup recovery: any job in pending/running at boot time is stale and must
// be marked failed (pg-boss entry is gone after a restart).
export async function recoverStaleSourceImportJobs() {
  const result = await db
    .update(sourceImportJobs)
    .set({
      status: "failed",
      errorMessage: "server restarted before job completed",
      progressStage: "failed",
      finishedAt: new Date(),
    })
    .where(
      and(
        sql`${sourceImportJobs.status} IN ('pending', 'running')`
      )
    )
    .returning({ id: sourceImportJobs.id });
  if (result.length > 0) {
    console.log(
      `[source-import] marked ${result.length} stale job(s) as failed on startup`
    );
  }
}
