import { and, eq } from "drizzle-orm";
import { db } from "../db/index.js";
import {
  documents,
  ontologies,
  ontologyCollibraSources,
  ontologyDocuments,
} from "../db/schema.js";
import {
  assetToMarkdown,
  getAssetDetails,
  getCollibraBaseUrl,
  listGlossaryAssets,
} from "../services/collibra.js";
import {
  abortLocalJob,
  enqueueGeneration,
  type CollibraImportJobData,
} from "./boss.js";

const SOURCE_ID = "collibra";
const ASSET_CONCURRENCY = 5;
const CANCEL_POLL_MS = 2000;

function slugify(name: string): string {
  return (
    name
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "_")
      .replace(/^_+|_+$/g, "")
      .slice(0, 80) || "asset"
  );
}

async function isCancelRequested(ontologyId: string): Promise<boolean> {
  const [row] = await db
    .select({ cancelRequested: ontologies.cancelRequested })
    .from(ontologies)
    .where(eq(ontologies.id, ontologyId));
  return row?.cancelRequested ?? false;
}

async function setStage(ontologyId: string, progress: number, stage: string) {
  await db
    .update(ontologies)
    .set({ progress, progressStage: stage, updatedAt: new Date() })
    .where(eq(ontologies.id, ontologyId));
}

async function importOneAsset(
  assetId: string,
  baseUrl: string
): Promise<string> {
  const existing = await db
    .select({ id: documents.id })
    .from(documents)
    .where(
      and(
        eq(documents.sourceId, SOURCE_ID),
        eq(documents.sourceDocumentId, assetId)
      )
    )
    .limit(1);
  if (existing.length > 0) return existing[0].id;

  const asset = await getAssetDetails(assetId);
  if (!asset) {
    throw new Error(`Collibra asset ${assetId} not found`);
  }
  const markdown = assetToMarkdown(asset, baseUrl);
  const filename = `${slugify(asset.displayName)}.md`;
  const [doc] = await db
    .insert(documents)
    .values({
      filename,
      originalName: `${asset.displayName}.md`,
      mimeType: "text/markdown",
      sizeBytes: Buffer.byteLength(markdown, "utf-8"),
      content: markdown,
      sourceId: SOURCE_ID,
      sourceDocumentId: assetId,
    })
    .returning({ id: documents.id });
  return doc.id;
}

export async function handleCollibraImportJob(
  data: CollibraImportJobData,
  signal: AbortSignal
) {
  const { ontologyId, existingDocumentIds, useCase, pipeline } = data;
  console.log(`[collibra-import] starting for ontology ${ontologyId}`);

  if (await isCancelRequested(ontologyId)) {
    await finalizeCancelled(ontologyId);
    return;
  }

  const cancelPoll = setInterval(async () => {
    try {
      if (await isCancelRequested(ontologyId)) {
        clearInterval(cancelPoll);
        abortLocalJob(ontologyId);
      }
    } catch (err) {
      console.error("[collibra-import] cancel poll error:", err);
    }
  }, CANCEL_POLL_MS);

  try {
    await db
      .update(ontologies)
      .set({
        status: "generating",
        progress: 1,
        progressStage: "importing from Collibra",
        cancelRequested: false,
        errorMessage: null,
        updatedAt: new Date(),
      })
      .where(eq(ontologies.id, ontologyId));

    const sources = await db
      .select({
        glossaryId: ontologyCollibraSources.glossaryId,
        glossaryName: ontologyCollibraSources.glossaryName,
        assetIds: ontologyCollibraSources.assetIds,
      })
      .from(ontologyCollibraSources)
      .where(eq(ontologyCollibraSources.ontologyId, ontologyId));

    await setStage(ontologyId, 2, "listing glossary assets");
    const uniqueAssetIds = new Set<string>();
    for (const s of sources) {
      const explicit = Array.isArray(s.assetIds) ? (s.assetIds as string[]) : [];
      if (explicit.length > 0) {
        for (const id of explicit) uniqueAssetIds.add(id);
        continue;
      }
      // Empty assetIds => import every asset currently in the glossary
      const resolved: string[] = [];
      let cursor: string | undefined = undefined;
      let page = 0;
      while (true) {
        if (signal.aborted) return;
        const { items, nextCursor } = await listGlossaryAssets(s.glossaryId, {
          cursor,
          limit: 500,
        });
        for (const a of items) {
          uniqueAssetIds.add(a.id);
          resolved.push(a.id);
        }
        page += 1;
        if (!nextCursor || items.length === 0) break;
        cursor = nextCursor;
      }
      // Persist the resolved assetIds so the UI can attribute imported docs
      // back to this glossary.
      await db
        .update(ontologyCollibraSources)
        .set({ assetIds: resolved })
        .where(
          and(
            eq(ontologyCollibraSources.ontologyId, ontologyId),
            eq(ontologyCollibraSources.glossaryId, s.glossaryId)
          )
        );
      console.log(
        `[collibra-import] listed ${uniqueAssetIds.size} assets so far (after glossary "${s.glossaryName}", ${page} page(s))`
      );
    }
    const assetIds = [...uniqueAssetIds];
    console.log(
      `[collibra-import] ${assetIds.length} unique assets across ${sources.length} glossaries for ${ontologyId}`
    );

    const baseUrl = await getCollibraBaseUrl();
    const importedDocIds: string[] = [];

    let nextIndex = 0;
    const processed = { done: 0 };
    const worker = async () => {
      while (true) {
        if (signal.aborted) return;
        if (await isCancelRequested(ontologyId)) return;
        const i = nextIndex++;
        if (i >= assetIds.length) return;
        const docId = await importOneAsset(assetIds[i], baseUrl);
        importedDocIds.push(docId);
        processed.done += 1;
        const pct =
          assetIds.length === 0
            ? 5
            : Math.min(5 + Math.round((processed.done / assetIds.length) * 15), 20);
        await setStage(ontologyId, pct, "importing from Collibra");
      }
    };
    const workers = Array.from(
      { length: Math.min(ASSET_CONCURRENCY, Math.max(assetIds.length, 1)) },
      worker
    );
    await Promise.all(workers);

    if (signal.aborted || (await isCancelRequested(ontologyId))) {
      await finalizeCancelled(ontologyId);
      return;
    }

    // Link imported documents to the ontology (skip any that were already linked)
    const allDocIds = [...new Set([...existingDocumentIds, ...importedDocIds])];
    if (allDocIds.length > 0) {
      const existingLinks = await db
        .select({ documentId: ontologyDocuments.documentId })
        .from(ontologyDocuments)
        .where(eq(ontologyDocuments.ontologyId, ontologyId));
      const already = new Set(existingLinks.map((l) => l.documentId));
      const toLink = allDocIds.filter((id) => !already.has(id));
      if (toLink.length > 0) {
        await db.insert(ontologyDocuments).values(
          toLink.map((documentId) => ({ ontologyId, documentId }))
        );
      }
    }

    await setStage(ontologyId, 20, "imported, queueing generation");

    await enqueueGeneration({
      ontologyId,
      documentIds: allDocIds,
      useCase,
      pipeline,
    });

    console.log(
      `[collibra-import] done for ${ontologyId} — imported ${importedDocIds.length}, total docs ${allDocIds.length}`
    );
  } catch (err) {
    if (signal.aborted) {
      await finalizeCancelled(ontologyId);
      return;
    }
    const message = err instanceof Error ? err.message : "Unknown error";
    console.error(`[collibra-import] failed for ${ontologyId}:`, err);
    await db
      .update(ontologies)
      .set({
        status: "failed",
        errorMessage: `Collibra import failed: ${message}`,
        progressStage: "failed",
        updatedAt: new Date(),
      })
      .where(eq(ontologies.id, ontologyId));
  } finally {
    clearInterval(cancelPoll);
  }
}

async function finalizeCancelled(ontologyId: string) {
  await db
    .update(ontologies)
    .set({
      status: "cancelled",
      progressStage: "cancelled",
      updatedAt: new Date(),
    })
    .where(eq(ontologies.id, ontologyId));
}
