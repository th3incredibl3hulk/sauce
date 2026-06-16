import { eq, inArray } from "drizzle-orm";
import { db } from "../db/index.js";
import {
  ontologies,
  documents,
  entityProvenance,
  appliedChangeSets,
} from "../db/schema.js";
import { ttlToTriples } from "../services/ttl-editor.js";
import {
  generateFromDocs,
  generateFromTriples,
  generateHybrid,
  MAX_OUTPUT_TOKENS,
} from "../services/anthropic.js";
import { extractTriples, type Triple } from "../services/ner.js";
import {
  buildNerProvenance,
  buildDirectProvenance,
  buildAltLabelProvenance,
  type ProvenanceRow,
} from "../services/provenance.js";
import { classifyDocument } from "../services/doc-classifier.js";
import {
  extractFor,
  mergeResults,
  type AltLabel,
  type ResidualProse,
} from "../services/hybrid-extractors.js";
import { abortLocalJob, type GenerationJobData } from "./boss.js";

const CANCEL_POLL_MS = 2000;
const MIN_PROGRESS_WRITE_MS = 500;

async function setProgress(
  ontologyId: string,
  progress: number,
  stage: string
) {
  await db
    .update(ontologies)
    .set({ progress, progressStage: stage, updatedAt: new Date() })
    .where(eq(ontologies.id, ontologyId));
}

async function isCancelRequested(ontologyId: string): Promise<boolean> {
  const [row] = await db
    .select({ cancelRequested: ontologies.cancelRequested })
    .from(ontologies)
    .where(eq(ontologies.id, ontologyId));
  return row?.cancelRequested ?? false;
}

function isAbortError(err: unknown): boolean {
  if (!err || typeof err !== "object") return false;
  const name = (err as { name?: string }).name;
  return name === "AbortError" || name === "APIUserAbortError";
}

export async function handleGenerationJob(
  data: GenerationJobData,
  signal: AbortSignal
) {
  const { ontologyId, documentIds, useCase, pipeline } = data;
  const startTime = Date.now();
  console.log(`[${pipeline}] starting generation for ontology ${ontologyId}`);

  if (await isCancelRequested(ontologyId)) {
    await finalizeCancelled(ontologyId, startTime);
    return;
  }

  const cancelPoll = setInterval(async () => {
    try {
      if (await isCancelRequested(ontologyId)) {
        clearInterval(cancelPoll);
        abortLocalJob(ontologyId);
      }
    } catch (err) {
      console.error("[worker] cancel poll error:", err);
    }
  }, CANCEL_POLL_MS);

  try {
    await db
      .update(ontologies)
      .set({
        status: "generating",
        progress: 5,
        progressStage: "loading documents",
        cancelRequested: false,
        errorMessage: null,
        updatedAt: new Date(),
      })
      .where(eq(ontologies.id, ontologyId));

    const docs = await db
      .select({
        id: documents.id,
        filename: documents.filename,
        content: documents.content,
        sourceId: documents.sourceId,
        documentClass: documents.documentClass,
      })
      .from(documents)
      .where(inArray(documents.id, documentIds));

    if (signal.aborted || (await isCancelRequested(ontologyId))) {
      await finalizeCancelled(ontologyId, startTime);
      return;
    }

    let triplesCount = 0;
    let nerTriples: Triple[] = [];
    let hybridAltLabels: AltLabel[] = [];
    let hybridResidual: ResidualProse[] = [];
    let result;
    if (pipeline === "hybrid") {
      await setProgress(ontologyId, 10, "classifying documents");
      const classified = await Promise.all(
        docs.map(async (d) => ({
          doc: d,
          cls: (await classifyDocument(d)).class,
        }))
      );
      const classCounts = classified.reduce<Record<string, number>>((acc, c) => {
        acc[c.cls] = (acc[c.cls] ?? 0) + 1;
        return acc;
      }, {});
      console.log(
        `[hybrid] classified ${classified.length} docs: ${JSON.stringify(classCounts)}`
      );

      if (signal.aborted || (await isCancelRequested(ontologyId))) {
        await finalizeCancelled(ontologyId, startTime);
        return;
      }

      await setProgress(ontologyId, 20, "extracting");
      const merged = mergeResults(
        classified.map(({ doc, cls }) => extractFor(cls, doc))
      );
      nerTriples = merged.seedTriples;
      hybridAltLabels = merged.altLabels;
      hybridResidual = merged.residualProse;
      triplesCount = nerTriples.length;
      console.log(
        `[hybrid] extracted ${nerTriples.length} seed triples, ${hybridAltLabels.length} alt labels, ${hybridResidual.length} residual prose docs`
      );

      if (signal.aborted || (await isCancelRequested(ontologyId))) {
        await finalizeCancelled(ontologyId, startTime);
        return;
      }

      await setProgress(ontologyId, 30, "calling Claude");
      result = await generateHybrid(
        nerTriples,
        hybridAltLabels,
        hybridResidual,
        useCase,
        {
          signal,
          onTokenProgress: throttledProgress(ontologyId, 30, 90),
        }
      );
    } else if (pipeline === "ner") {
      await setProgress(ontologyId, 10, "extracting triples");
      nerTriples = extractTriples(docs);
      triplesCount = nerTriples.length;
      console.log(`[NER] extracted ${nerTriples.length} triples from ${docs.length} docs`);
      await setProgress(ontologyId, 20, "calling Claude");

      if (signal.aborted || (await isCancelRequested(ontologyId))) {
        await finalizeCancelled(ontologyId, startTime);
        return;
      }

      result = await generateFromTriples(nerTriples, useCase, {
        signal,
        onTokenProgress: throttledProgress(ontologyId, 20, 90),
      });
    } else {
      await setProgress(ontologyId, 15, "calling Claude");
      result = await generateFromDocs(docs, useCase, {
        signal,
        onTokenProgress: throttledProgress(ontologyId, 15, 90),
      });
    }

    await setProgress(ontologyId, 95, "finalizing");

    let provenanceRows: ProvenanceRow[] = [];
    try {
      if (pipeline === "hybrid") {
        provenanceRows = [
          ...buildNerProvenance(result.ttl, nerTriples),
          ...buildAltLabelProvenance(result.ttl, hybridAltLabels),
        ];
      } else if (pipeline === "ner") {
        provenanceRows = buildNerProvenance(result.ttl, nerTriples);
      } else {
        provenanceRows = buildDirectProvenance(result.ttl, docs);
      }
    } catch (err) {
      console.error(`[${pipeline}] provenance build failed for ${ontologyId}:`, err);
    }

    const generationTimeMs = Date.now() - startTime;
    console.log(
      `[${pipeline}] tokens: ${result.inputTokens} in / ${result.outputTokens} out | time: ${generationTimeMs}ms${triplesCount ? ` | triples: ${triplesCount}` : ""}`
    );

    const initialAdditions = (() => {
      try {
        return ttlToTriples(result.ttl);
      } catch (err) {
        console.error(`[${pipeline}] ttlToTriples failed for ${ontologyId}:`, err);
        return [];
      }
    })();

    await db.transaction(async (tx) => {
      await tx
        .update(ontologies)
        .set({
          status: "completed",
          ttlContent: result.ttl,
          inputTokens: result.inputTokens,
          outputTokens: result.outputTokens,
          generationTimeMs,
          progress: 100,
          progressStage: "done",
          updatedAt: new Date(),
        })
        .where(eq(ontologies.id, ontologyId));

      // Replace any previous provenance rows for this ontology (relaunch case).
      await tx
        .delete(entityProvenance)
        .where(eq(entityProvenance.ontologyId, ontologyId));

      if (provenanceRows.length > 0) {
        await tx
          .insert(entityProvenance)
          .values(provenanceRows.map((r) => ({ ...r, ontologyId })));
      }

      // If this ontology already has history, this run is a relaunch from a
      // cleared state; otherwise it's the very first generation.
      const prior = await tx
        .select({ id: appliedChangeSets.id })
        .from(appliedChangeSets)
        .where(eq(appliedChangeSets.ontologyId, ontologyId))
        .limit(1);
      const summary =
        prior.length > 0
          ? `Reset from scratch (${pipeline})`
          : `Initial generation (${pipeline})`;

      await tx.insert(appliedChangeSets).values({
        ontologyId,
        conversationId: null,
        summary,
        additions: initialAdditions,
        removals: [],
        edits: [],
        inputTokens: result.inputTokens,
        outputTokens: result.outputTokens,
      });
    });

    console.log(
      `[${pipeline}] completed ontology ${ontologyId} (${provenanceRows.length} provenance rows)`
    );
  } catch (err) {
    const generationTimeMs = Date.now() - startTime;
    if (isAbortError(err) || signal.aborted) {
      console.log(`[${pipeline}] cancelled ontology ${ontologyId}`);
      await finalizeCancelled(ontologyId, startTime);
      return;
    }
    const message = err instanceof Error ? err.message : "Unknown error";
    console.error(`[${pipeline}] generation failed for ${ontologyId}:`, err);
    await db
      .update(ontologies)
      .set({
        status: "failed",
        errorMessage: message,
        generationTimeMs,
        progressStage: "failed",
        updatedAt: new Date(),
      })
      .where(eq(ontologies.id, ontologyId));
  } finally {
    clearInterval(cancelPoll);
  }
}

async function finalizeCancelled(ontologyId: string, startTime: number) {
  await db
    .update(ontologies)
    .set({
      status: "cancelled",
      generationTimeMs: Date.now() - startTime,
      progressStage: "cancelled",
      updatedAt: new Date(),
    })
    .where(eq(ontologies.id, ontologyId));
}

function throttledProgress(
  ontologyId: string,
  startPct: number,
  endPct: number
): (outputTokenEstimate: number) => void {
  let lastWrite = 0;
  let lastPct = startPct;
  return (tokens: number) => {
    const pct = Math.min(
      endPct,
      Math.round(startPct + (tokens / MAX_OUTPUT_TOKENS) * (endPct - startPct))
    );
    if (pct === lastPct) return;
    const now = Date.now();
    if (now - lastWrite < MIN_PROGRESS_WRITE_MS) return;
    lastWrite = now;
    lastPct = pct;
    db.update(ontologies)
      .set({ progress: pct, progressStage: "calling Claude", updatedAt: new Date() })
      .where(eq(ontologies.id, ontologyId))
      .catch((err) => console.error("[worker] progress write failed:", err));
  };
}
