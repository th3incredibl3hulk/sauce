import { PgBoss } from "pg-boss";

export const QUEUE_NAME = "ontology-generation";
export const COLLIBRA_QUEUE_NAME = "collibra-import";
export const SOURCE_IMPORT_QUEUE_NAME = "source-import";

export interface GenerationJobData {
  ontologyId: string;
  documentIds: string[];
  useCase: string;
  pipeline: "direct" | "ner" | "hybrid";
}

export interface CollibraImportJobData {
  ontologyId: string;
  useCase: string;
  pipeline: "direct" | "ner" | "hybrid";
  existingDocumentIds: string[];
}

export interface SourceImportJobData {
  jobId: string;
  sourceId: string;
}

export type JobHandler = (
  data: GenerationJobData,
  signal: AbortSignal
) => Promise<void>;

export type CollibraImportHandler = (
  data: CollibraImportJobData,
  signal: AbortSignal
) => Promise<void>;

export type SourceImportHandler = (
  data: SourceImportJobData,
  signal: AbortSignal
) => Promise<void>;

let boss: PgBoss | null = null;
const activeControllers = new Map<string, AbortController>();

export async function startQueue(
  handler: JobHandler,
  collibraHandler: CollibraImportHandler,
  sourceImportHandler: SourceImportHandler
) {
  const url =
    process.env.DATABASE_URL ||
    "postgresql://onto:onto@localhost:5432/ontology_builder";

  boss = new PgBoss(url);
  boss.on("error", (err) => console.error("[pg-boss] error:", err));

  await boss.start();
  await boss.createQueue(QUEUE_NAME);
  await boss.createQueue(COLLIBRA_QUEUE_NAME);
  await boss.createQueue(SOURCE_IMPORT_QUEUE_NAME);

  await boss.work<GenerationJobData>(
    QUEUE_NAME,
    { batchSize: 1, localConcurrency: 2 },
    async ([job]) => {
      const { ontologyId } = job.data;
      const controller = new AbortController();
      activeControllers.set(ontologyId, controller);
      const onJobAbort = () => controller.abort();
      job.signal.addEventListener("abort", onJobAbort);
      try {
        await handler(job.data, controller.signal);
      } finally {
        job.signal.removeEventListener("abort", onJobAbort);
        activeControllers.delete(ontologyId);
      }
    }
  );

  await boss.work<CollibraImportJobData>(
    COLLIBRA_QUEUE_NAME,
    { batchSize: 1, localConcurrency: 2 },
    async ([job]) => {
      const { ontologyId } = job.data;
      const controller = new AbortController();
      activeControllers.set(ontologyId, controller);
      const onJobAbort = () => controller.abort();
      job.signal.addEventListener("abort", onJobAbort);
      try {
        await collibraHandler(job.data, controller.signal);
      } finally {
        job.signal.removeEventListener("abort", onJobAbort);
        activeControllers.delete(ontologyId);
      }
    }
  );

  await boss.work<SourceImportJobData>(
    SOURCE_IMPORT_QUEUE_NAME,
    { batchSize: 1, localConcurrency: 3 },
    async ([job]) => {
      const { jobId } = job.data;
      const controller = new AbortController();
      activeControllers.set(jobId, controller);
      const onJobAbort = () => controller.abort();
      job.signal.addEventListener("abort", onJobAbort);
      try {
        await sourceImportHandler(job.data, controller.signal);
      } finally {
        job.signal.removeEventListener("abort", onJobAbort);
        activeControllers.delete(jobId);
      }
    }
  );

  console.log(
    `[pg-boss] started, workers on '${QUEUE_NAME}', '${COLLIBRA_QUEUE_NAME}', '${SOURCE_IMPORT_QUEUE_NAME}'`
  );
}

export async function enqueueSourceImport(
  data: SourceImportJobData
): Promise<string | null> {
  if (!boss) throw new Error("Queue not started");
  return boss.send(SOURCE_IMPORT_QUEUE_NAME, data);
}

export async function enqueueGeneration(
  data: GenerationJobData
): Promise<string | null> {
  if (!boss) throw new Error("Queue not started");
  return boss.send(QUEUE_NAME, data);
}

export async function enqueueCollibraImport(
  data: CollibraImportJobData
): Promise<string | null> {
  if (!boss) throw new Error("Queue not started");
  return boss.send(COLLIBRA_QUEUE_NAME, data);
}

export function abortLocalJob(ontologyId: string): boolean {
  const controller = activeControllers.get(ontologyId);
  if (!controller) return false;
  controller.abort();
  return true;
}

export async function stopQueue() {
  if (boss) await boss.stop();
}
