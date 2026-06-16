import { sql, eq, and, desc } from "drizzle-orm";
import { db } from "../db/index.js";
import { projects, ontologies } from "../db/schema.js";

export interface KbSearchHit {
  documentId: string;
  name: string;
  folderPath: string | null;
  snippet: string;
  score: number;
}

export interface OntologySearchHit {
  ontologyId: string;
  pipeline: string;
  snippet: string;
  score: number;
}

export interface FactSearchHit {
  factId: string;
  text: string;
  snippet: string;
  score: number;
}

export interface ContextResult {
  kb: KbSearchHit[];
  ontology: OntologySearchHit[] | null;
  facts: FactSearchHit[];
}

const HEADLINE_OPTS =
  "MaxFragments=3,MinWords=5,MaxWords=25,StartSel=<<,StopSel=>>";

export async function searchKb(
  projectId: string,
  query: string,
  limit = 10,
  versionId: string | null = null
): Promise<KbSearchHit[]> {
  const trimmed = query.trim();
  if (!trimmed) return [];
  // No version resolved (project has no default and caller didn't supply
  // ?version=). Return empty rather than leak items from every version.
  if (!versionId) return [];

  const rows = (await db.execute<{
    document_id: string;
    original_name: string;
    folder_path: string | null;
    snippet: string;
    score: number;
  }>(sql`
    SELECT d.id AS document_id,
           d.original_name,
           ki.folder_path,
           ts_headline('english', d.content, q, ${HEADLINE_OPTS}) AS snippet,
           ts_rank_cd(d.tsv, q) AS score
    FROM project_kb_items ki
    JOIN documents d ON d.id = ki.document_id,
         plainto_tsquery('english', ${trimmed}) q
    WHERE ki.project_id = ${projectId}
      AND ki.version_id = ${versionId}
      AND d.tsv @@ q
    ORDER BY score DESC
    LIMIT ${limit}
  `)) as unknown as {
    document_id: string;
    original_name: string;
    folder_path: string | null;
    snippet: string;
    score: number;
  }[];

  return rows.map((r) => ({
    documentId: r.document_id,
    name: r.original_name,
    folderPath: r.folder_path,
    snippet: r.snippet,
    score: Number(r.score),
  }));
}

export async function searchOntology(
  projectId: string,
  query: string,
  limit = 10
): Promise<OntologySearchHit[] | null> {
  const trimmed = query.trim();
  if (!trimmed) return null;

  const [project] = await db
    .select({ ontologyGroupId: projects.ontologyGroupId })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project || !project.ontologyGroupId) return null;

  const groupRuns = await db
    .select({
      id: ontologies.id,
      pipeline: ontologies.pipeline,
      ttlContent: ontologies.ttlContent,
    })
    .from(ontologies)
    .where(
      and(
        eq(ontologies.groupId, project.ontologyGroupId),
        eq(ontologies.status, "completed")
      )
    )
    .orderBy(desc(ontologies.createdAt));

  if (!groupRuns.length) return [];

  const hits: OntologySearchHit[] = [];
  for (const run of groupRuns) {
    if (!run.ttlContent) continue;
    const rows = (await db.execute<{ snippet: string; score: number }>(sql`
      SELECT ts_headline('english', ${run.ttlContent}, q, ${HEADLINE_OPTS}) AS snippet,
             ts_rank_cd(to_tsvector('english', ${run.ttlContent}), q) AS score
      FROM plainto_tsquery('english', ${trimmed}) q
      WHERE to_tsvector('english', ${run.ttlContent}) @@ q
    `)) as unknown as { snippet: string; score: number }[];
    for (const r of rows) {
      hits.push({
        ontologyId: run.id,
        pipeline: run.pipeline,
        snippet: r.snippet,
        score: Number(r.score),
      });
    }
  }
  hits.sort((a, b) => b.score - a.score);
  return hits.slice(0, limit);
}

// BM25 search over the project's "ready" facts (plain-English sentences).
export async function searchFacts(
  projectId: string,
  query: string,
  limit = 10
): Promise<FactSearchHit[]> {
  const trimmed = query.trim();
  if (!trimmed) return [];

  const rows = (await db.execute<{
    id: string;
    text: string;
    snippet: string;
    score: number;
  }>(sql`
    SELECT f.id,
           f.text,
           ts_headline('english', f.text, q, ${HEADLINE_OPTS}) AS snippet,
           ts_rank_cd(f.tsv, q) AS score
    FROM project_facts f,
         plainto_tsquery('english', ${trimmed}) q
    WHERE f.project_id = ${projectId}
      AND f.status = 'ready'
      AND f.tsv @@ q
    ORDER BY score DESC
    LIMIT ${limit}
  `)) as unknown as {
    id: string;
    text: string;
    snippet: string;
    score: number;
  }[];

  return rows.map((r) => ({
    factId: r.id,
    text: r.text,
    snippet: r.snippet,
    score: Number(r.score),
  }));
}

// Combined search — used by the REST /search endpoint and the built-in UI tester.
export async function searchProjectContext(
  projectId: string,
  query: string,
  limit = 10,
  versionId: string | null = null
): Promise<ContextResult> {
  const [kb, ontology, facts] = await Promise.all([
    searchKb(projectId, query, limit, versionId),
    searchOntology(projectId, query, limit),
    searchFacts(projectId, query, limit),
  ]);
  return { kb, ontology, facts };
}
