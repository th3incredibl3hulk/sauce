import { getCollibraConfig } from "./credentials.js";

export class CollibraNotConfiguredError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "CollibraNotConfiguredError";
  }
}

export class CollibraApiError extends Error {
  readonly status: number;
  constructor(message: string, status: number) {
    super(message);
    this.name = "CollibraApiError";
    this.status = status;
  }
}

interface CollibraConfig {
  baseUrl: string;
  oauthClientId?: string;
  oauthClientSecret?: string;
  username?: string;
  password?: string;
}

async function readConfig(): Promise<CollibraConfig> {
  return getCollibraConfig();
}

let cachedToken: { value: string; expiresAt: number } | null = null;

async function fetchAccessToken(cfg: CollibraConfig): Promise<string> {
  const now = Date.now();
  if (cachedToken && cachedToken.expiresAt - 60_000 > now) {
    return cachedToken.value;
  }
  const body = new URLSearchParams({
    grant_type: "client_credentials",
    client_id: cfg.oauthClientId!,
    client_secret: cfg.oauthClientSecret!,
  });
  const res = await fetch(`${cfg.baseUrl}/rest/oauth/v2/token`, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: body.toString(),
  });
  if (!res.ok) {
    const text = await res.text();
    throw new CollibraApiError(
      `OAuth token request failed: HTTP ${res.status} ${text.slice(0, 300)}`,
      res.status
    );
  }
  const payload = (await res.json()) as { access_token: string; expires_in?: number };
  const expiresInMs = (payload.expires_in ?? 3600) * 1000;
  cachedToken = { value: payload.access_token, expiresAt: now + expiresInMs };
  return payload.access_token;
}

async function authHeader(cfg: CollibraConfig): Promise<string> {
  if (cfg.oauthClientId && cfg.oauthClientSecret) {
    const token = await fetchAccessToken(cfg);
    return `Bearer ${token}`;
  }
  const encoded = Buffer.from(`${cfg.username}:${cfg.password}`).toString("base64");
  return `Basic ${encoded}`;
}

async function collibraFetch(path: string, init?: RequestInit): Promise<Response> {
  const cfg = await readConfig();
  const auth = await authHeader(cfg);
  const headers = new Headers(init?.headers);
  headers.set("Authorization", auth);
  if (!headers.has("Accept")) headers.set("Accept", "application/json");
  if (init?.body && !headers.has("Content-Type")) {
    headers.set("Content-Type", "application/json");
  }
  const res = await fetch(`${cfg.baseUrl}${path}`, { ...init, headers });
  if (!res.ok) {
    const text = await res.text();
    throw new CollibraApiError(
      `Collibra ${init?.method ?? "GET"} ${path} failed: HTTP ${res.status} ${text.slice(0, 300)}`,
      res.status
    );
  }
  return res;
}

async function gql<T>(query: string, variables: Record<string, unknown>): Promise<T> {
  const res = await collibraFetch("/graphql/knowledgeGraph/v1", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ query, variables }),
  });
  const json = (await res.json()) as { data?: T; errors?: Array<{ message: string }> };
  if (json.errors && json.errors.length > 0) {
    throw new CollibraApiError(
      `Collibra GraphQL errors: ${json.errors.map((e) => e.message).join("; ")}`,
      500
    );
  }
  if (!json.data) {
    throw new CollibraApiError("Collibra GraphQL returned no data", 500);
  }
  return json.data;
}

async function pMapConcurrent<T, R>(
  items: T[],
  concurrency: number,
  mapper: (item: T, index: number) => Promise<R>
): Promise<R[]> {
  const results = new Array<R>(items.length);
  let cursor = 0;
  const worker = async () => {
    while (true) {
      const i = cursor++;
      if (i >= items.length) return;
      results[i] = await mapper(items[i], i);
    }
  };
  const workers = Array.from({ length: Math.min(concurrency, items.length) }, worker);
  await Promise.all(workers);
  return results;
}

export interface CollibraGlossary {
  id: string;
  name: string;
  description: string | null;
  community: string | null;
  assetCount: number;
}

interface DomainTypeResult {
  results: Array<{ id: string; name: string }>;
}

interface DomainResult {
  results: Array<{
    id: string;
    name: string;
    description?: string | null;
    community?: { name?: string } | null;
  }>;
}

export async function listGlossaries(): Promise<CollibraGlossary[]> {
  const dtRes = await collibraFetch("/rest/2.0/domainTypes?limit=1000");
  const domainTypes = (await dtRes.json()) as DomainTypeResult;
  const glossaryTypes = domainTypes.results.filter((t) => t.name === "Glossary");
  if (glossaryTypes.length === 0) return [];

  const domainResults: DomainResult["results"] = [];
  for (const type of glossaryTypes) {
    const dRes = await collibraFetch(
      `/rest/2.0/domains?typeIds=${encodeURIComponent(type.id)}&limit=1000`
    );
    const domains = (await dRes.json()) as DomainResult;
    domainResults.push(...domains.results);
  }

  const counts = await pMapConcurrent(domainResults, 10, async (domain) => {
    const res = await collibraFetch(
      `/rest/2.0/assets?domainId=${encodeURIComponent(domain.id)}&limit=0&countLimit=-1`
    );
    const json = (await res.json()) as { total?: number };
    return json.total ?? 0;
  });

  return domainResults.map((d, i) => ({
    id: d.id,
    name: d.name,
    description: d.description ?? null,
    community: d.community?.name ?? null,
    assetCount: counts[i],
  }));
}

export interface CollibraDataProductDomain {
  id: string;
  name: string;
  description: string | null;
  community: string | null;
  assetCount: number;
}

const DATA_PRODUCT_DOMAIN_TYPE_NAMES = [
  "Data Product Catalog",
  "Data Products",
  "Data Product",
];
const DATA_PRODUCT_ASSET_TYPE_NAME = "Data Product";

export async function listDataProductDomains(): Promise<CollibraDataProductDomain[]> {
  const dtRes = await collibraFetch("/rest/2.0/domainTypes?limit=1000");
  const domainTypes = (await dtRes.json()) as DomainTypeResult;
  const dpTypes = domainTypes.results.filter((t) =>
    DATA_PRODUCT_DOMAIN_TYPE_NAMES.includes(t.name)
  );
  if (dpTypes.length === 0) return [];

  const domainResults: DomainResult["results"] = [];
  for (const type of dpTypes) {
    const dRes = await collibraFetch(
      `/rest/2.0/domains?typeIds=${encodeURIComponent(type.id)}&limit=1000`
    );
    const domains = (await dRes.json()) as DomainResult;
    domainResults.push(...domains.results);
  }

  // Resolve the "Data Product" asset type id so per-domain count reflects
  // only Data Product assets, not the domain's full asset list.
  let dpTypeId: string | null = null;
  try {
    const atRes = await collibraFetch(
      `/rest/2.0/assetTypes?name=${encodeURIComponent(DATA_PRODUCT_ASSET_TYPE_NAME)}&limit=10`
    );
    const at = (await atRes.json()) as {
      results?: { id: string; name: string }[];
    };
    dpTypeId =
      at.results?.find((t) => t.name === DATA_PRODUCT_ASSET_TYPE_NAME)?.id ??
      null;
  } catch {
    dpTypeId = null;
  }

  const counts = await pMapConcurrent(domainResults, 10, async (domain) => {
    const url = dpTypeId
      ? `/rest/2.0/assets?domainId=${encodeURIComponent(domain.id)}&typeIds=${encodeURIComponent(dpTypeId)}&limit=0&countLimit=-1`
      : `/rest/2.0/assets?domainId=${encodeURIComponent(domain.id)}&limit=0&countLimit=-1`;
    const res = await collibraFetch(url);
    const json = (await res.json()) as { total?: number };
    return json.total ?? 0;
  });

  return domainResults.map((d, i) => ({
    id: d.id,
    name: d.name,
    description: d.description ?? null,
    community: d.community?.name ?? null,
    assetCount: counts[i],
  }));
}

export async function listDataProductAssets(
  domainId: string,
  opts: { cursor?: string; limit?: number } = {}
): Promise<{ items: CollibraAssetSummary[]; nextCursor: string | null }> {
  const limit = opts.limit ?? 200;
  const variables: Record<string, unknown> = {
    domainId,
    limit,
    assetTypeName: DATA_PRODUCT_ASSET_TYPE_NAME,
  };
  const where = opts.cursor
    ? `{ domain: { id: { eq: $domainId } }, type: { name: { eq: $assetTypeName } }, id: { gt: $cursor } }`
    : `{ domain: { id: { eq: $domainId } }, type: { name: { eq: $assetTypeName } } }`;
  const queryParams = opts.cursor
    ? `$domainId: UUID!, $limit: Int!, $assetTypeName: String!, $cursor: UUID!`
    : `$domainId: UUID!, $limit: Int!, $assetTypeName: String!`;
  if (opts.cursor) variables.cursor = opts.cursor;

  const query = `
    query ListDataProductAssets(${queryParams}) {
      assets(
        where: ${where},
        order: { id: asc },
        limit: $limit
      ) {
        id
        displayName
        type { name }
        status { name }
      }
    }
  `;

  const data = await gql<{
    assets: Array<{
      id: string;
      displayName: string;
      type: { name: string } | null;
      status: { name: string } | null;
    }>;
  }>(query, variables);

  const items: CollibraAssetSummary[] = data.assets.map((a) => ({
    id: a.id,
    displayName: a.displayName,
    type: a.type?.name ?? null,
    status: a.status?.name ?? null,
  }));
  const nextCursor = items.length === limit ? items[items.length - 1].id : null;
  return { items, nextCursor };
}

export interface CollibraAssetSummary {
  id: string;
  displayName: string;
  type: string | null;
  status: string | null;
}

export async function listGlossaryAssets(
  domainId: string,
  opts: { cursor?: string; limit?: number } = {}
): Promise<{ items: CollibraAssetSummary[]; nextCursor: string | null }> {
  const limit = opts.limit ?? 200;
  const variables: Record<string, unknown> = { domainId, limit };
  const where = opts.cursor
    ? `{ domain: { id: { eq: $domainId } }, id: { gt: $cursor } }`
    : `{ domain: { id: { eq: $domainId } } }`;
  const queryParams = opts.cursor
    ? `$domainId: UUID!, $limit: Int!, $cursor: UUID!`
    : `$domainId: UUID!, $limit: Int!`;
  if (opts.cursor) variables.cursor = opts.cursor;

  const query = `
    query ListDomainAssets(${queryParams}) {
      assets(
        where: ${where},
        order: { id: asc },
        limit: $limit
      ) {
        id
        displayName
        type { name }
        status { name }
      }
    }
  `;

  const data = await gql<{
    assets: Array<{
      id: string;
      displayName: string;
      type: { name: string } | null;
      status: { name: string } | null;
    }>;
  }>(query, variables);

  const items: CollibraAssetSummary[] = data.assets.map((a) => ({
    id: a.id,
    displayName: a.displayName,
    type: a.type?.name ?? null,
    status: a.status?.name ?? null,
  }));
  const nextCursor = items.length === limit ? items[items.length - 1].id : null;
  return { items, nextCursor };
}

interface RelatedAsset {
  id: string;
  displayName: string;
  type: { name: string } | null;
  status: { name: string } | null;
}

interface Relation {
  type: {
    id: string;
    role: string | null;
    name?: string | null;
  } | null;
  target?: RelatedAsset | null;
  source?: RelatedAsset | null;
}

export interface CollibraAssetDetails {
  id: string;
  displayName: string;
  type: { name: string } | null;
  domain: { name: string } | null;
  status: { name: string } | null;
  stringAttributes: Array<{ stringValue: string; type: { name: string } | null }>;
  numericAttributes: Array<{ numericValue: number; type: { name: string } | null }>;
  booleanAttributes: Array<{ booleanValue: boolean; type: { name: string } | null }>;
  dateAttributes: Array<{ dateValue: string; type: { name: string } | null }>;
  outgoingRelations: Relation[];
  incomingRelations: Relation[];
}

// Heuristic matching for Data Product traversal. Tenants customize operating
// models, so we accept several variants AND allow overrides via env vars.
//   COLLIBRA_OUTPUT_PORT_TYPES="Output Port,Port"
//   COLLIBRA_COLUMN_TYPES="Column,Data Element,Field"
function envList(key: string, fallback: string[]): string[] {
  const raw = process.env[key];
  if (!raw) return fallback;
  return raw
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
}

const OUTPUT_PORT_TYPE_NAMES = envList("COLLIBRA_OUTPUT_PORT_TYPES", [
  "Output Port",
  "OutputPort",
  "Data Product Output Port",
]);
const OUTPUT_PORT_ROLE_HINTS = ["output port", "exposes", "has output"];
const COLUMN_TYPE_NAMES = envList("COLLIBRA_COLUMN_TYPES", [
  "Column",
  "Data Element",
  "Field",
  "Attribute",
]);
const COLUMN_ROLE_HINTS = ["column", "field", "attribute", "data element"];
// Data Set–style assets exposed by an output port. Kept deliberately narrow:
// a port exposes a Data Set, and the Data Set's direct columns are what the
// user actually wants. We don't walk further to avoid sweeping the rest of
// the graph (Tableau workbooks, schemas, etc.).
const DATA_SET_TYPE_NAMES = envList("COLLIBRA_DATA_SET_TYPES", [
  "Data Set",
  "Dataset",
]);

function lower(s: string | null | undefined): string {
  return (s ?? "").toLowerCase();
}

function typeNameMatches(
  typeName: string | null | undefined,
  candidates: string[]
): boolean {
  const n = lower(typeName);
  if (!n) return false;
  return candidates.some((c) => {
    const cl = c.toLowerCase();
    return n === cl || n.includes(cl);
  });
}

function roleMatches(rel: Relation, hints: string[]): boolean {
  const role = lower(rel.type?.role);
  const name = lower(rel.type?.name);
  return hints.some((h) => role.includes(h) || name.includes(h));
}

export interface CollibraColumnInfo {
  id: string;
  name: string;
  path: string | null;
  dataType: string | null;
  description: string | null;
}

export function findRelatedAssetIdsByType(
  asset: CollibraAssetDetails,
  typeCandidates: string[],
  roleHints: string[] = []
): string[] {
  const ids = new Set<string>();
  for (const rel of asset.outgoingRelations) {
    if (!rel.target) continue;
    if (
      typeNameMatches(rel.target.type?.name, typeCandidates) ||
      (roleHints.length > 0 && roleMatches(rel, roleHints))
    ) {
      ids.add(rel.target.id);
    }
  }
  for (const rel of asset.incomingRelations) {
    if (!rel.source) continue;
    if (
      typeNameMatches(rel.source.type?.name, typeCandidates) ||
      (roleHints.length > 0 && roleMatches(rel, roleHints))
    ) {
      ids.add(rel.source.id);
    }
  }
  return [...ids];
}

function summarizeRelations(
  asset: CollibraAssetDetails
): { direction: "out" | "in"; role: string; type: string }[] {
  const summary: { direction: "out" | "in"; role: string; type: string }[] = [];
  for (const r of asset.outgoingRelations) {
    summary.push({
      direction: "out",
      role: r.type?.role ?? r.type?.name ?? r.type?.id ?? "?",
      type: r.target?.type?.name ?? "?",
    });
  }
  for (const r of asset.incomingRelations) {
    summary.push({
      direction: "in",
      role: r.type?.role ?? r.type?.name ?? r.type?.id ?? "?",
      type: r.source?.type?.name ?? "?",
    });
  }
  return summary;
}

export function findOutputPortIds(dp: CollibraAssetDetails): string[] {
  const ids = findRelatedAssetIdsByType(
    dp,
    OUTPUT_PORT_TYPE_NAMES,
    OUTPUT_PORT_ROLE_HINTS
  );
  if (ids.length === 0) {
    // Help the user diagnose empty results by logging what *was* seen.
    const rels = summarizeRelations(dp);
    const distinctTypes = Array.from(new Set(rels.map((r) => r.type))).sort();
    const distinctRoles = Array.from(new Set(rels.map((r) => r.role))).sort();
    console.warn(
      `[collibra] no output ports found on data product ${dp.id} (${dp.displayName}). ` +
        `Relations seen: ${rels.length}. ` +
        `Target asset types: [${distinctTypes.join(", ")}]. ` +
        `Relation roles: [${distinctRoles.join(", ")}]. ` +
        `Override via COLLIBRA_OUTPUT_PORT_TYPES env var.`
    );
  } else {
    console.log(
      `[collibra] data product ${dp.id} (${dp.displayName}) → ${ids.length} output port(s)`
    );
  }
  return ids;
}

// IDs of Data Set assets exposed via the port's **outgoing** relations. We do
// not inspect incoming relations or walk beyond the Data Set itself.
function findOutgoingDataSetIds(port: CollibraAssetDetails): string[] {
  const ids = new Set<string>();
  for (const rel of port.outgoingRelations) {
    if (!rel.target) continue;
    if (typeNameMatches(rel.target.type?.name, DATA_SET_TYPE_NAMES)) {
      ids.add(rel.target.id);
    }
  }
  return [...ids];
}

export interface PortDataSet {
  id: string;
  name: string;
  type: string | null;
  columns: CollibraColumnInfo[];
  // Asset types observed on the Data Set's relations when no columns were
  // found — useful for tuning COLLIBRA_COLUMN_TYPES.
  availableRelationTypes?: string[];
}
export interface PortHierarchy {
  dataSets: PortDataSet[];
}

// For each outgoing Data Set on the port, fetch the Data Set once and
// collect its direct columns. Intentionally flat — no walking into Tables,
// Schemas, or other containers. Errors on one Data Set don't stop the others.
export async function discoverPortHierarchy(
  port: CollibraAssetDetails
): Promise<PortHierarchy> {
  const dsIds = findOutgoingDataSetIds(port);
  if (dsIds.length === 0) return { dataSets: [] };

  const dataSets = await Promise.all(
    dsIds.map(async (id): Promise<PortDataSet | null> => {
      let details: CollibraAssetDetails | null = null;
      let tryLimit = 1000;
      while (tryLimit >= 25) {
        try {
          details = await getAssetDetails(id, { relationsLimit: tryLimit });
          break;
        } catch (err) {
          const msg = err instanceof Error ? err.message : String(err);
          if (/exceeded the size limit/i.test(msg)) {
            const next = Math.floor(tryLimit / 2);
            console.warn(
              `[collibra] data set ${id} relationsLimit=${tryLimit} too large; retrying with ${next}`
            );
            tryLimit = next;
            continue;
          }
          console.warn(`[collibra] failed to fetch data set ${id}: ${msg}`);
          break;
        }
      }
      if (!details) return null;

      const colIds = findColumnIds(details);
      let columns: CollibraColumnInfo[] = [];
      if (colIds.length > 0) {
        try {
          columns = await getColumnInfos(colIds);
        } catch (err) {
          console.warn(
            `[collibra] failed to fetch columns for data set ${id}: ${
              err instanceof Error ? err.message : String(err)
            }`
          );
        }
      }

      const availableRelationTypes =
        columns.length === 0
          ? Array.from(
              new Set(summarizeRelations(details).map((r) => r.type))
            ).sort()
          : undefined;

      console.log(
        `[collibra] data set ${id} (${details.displayName}) → ${columns.length} column(s)`
      );

      return {
        id: details.id,
        name: details.displayName,
        type: details.type?.name ?? null,
        columns,
        availableRelationTypes,
      };
    })
  );

  return {
    dataSets: dataSets.filter((d): d is PortDataSet => d !== null),
  };
}

export function findColumnIds(asset: CollibraAssetDetails): string[] {
  const ids = findRelatedAssetIdsByType(
    asset,
    COLUMN_TYPE_NAMES,
    COLUMN_ROLE_HINTS
  );
  if (ids.length === 0) {
    const rels = summarizeRelations(asset);
    const distinctTypes = Array.from(new Set(rels.map((r) => r.type))).sort();
    console.warn(
      `[collibra] no columns found on asset ${asset.id} (${asset.displayName}, type=${asset.type?.name ?? "?"}). ` +
        `Target asset types: [${distinctTypes.join(", ")}]. ` +
        `Override via COLLIBRA_COLUMN_TYPES env var.`
    );
  }
  return ids;
}

// Fetch column-level info (path, data type, description) in a single batched
// query. `fullName` is queried first (Collibra's dotted hierarchical name used
// as the column path); if the tenant's schema does not expose it, we retry
// without the field and leave `path` null.
export async function getColumnInfos(
  columnIds: string[]
): Promise<CollibraColumnInfo[]> {
  if (columnIds.length === 0) return [];

  interface ColAsset {
    id: string;
    displayName: string;
    fullName?: string | null;
    type: { name: string } | null;
    stringAttributes: Array<{ stringValue: string; type: { name: string } | null }>;
  }

  const buildQuery = (withFullName: boolean) => `
    query GetColumnInfos($ids: [UUID!]!, $attrLimit: Int!, $idsLimit: Int!) {
      assets(where: { id: { in: $ids } }, limit: $idsLimit) {
        id
        displayName
        ${withFullName ? "fullName" : ""}
        type { name }
        stringAttributes(limit: $attrLimit) {
          stringValue
          type { name }
        }
      }
    }
  `;

  let assets: ColAsset[];
  try {
    const data = await gql<{ assets: ColAsset[] }>(buildQuery(true), {
      ids: columnIds,
      attrLimit: 20,
      idsLimit: columnIds.length,
    });
    assets = data.assets;
  } catch (err) {
    if (err instanceof CollibraApiError && /fullName/i.test(err.message)) {
      console.warn(
        "[collibra] `fullName` unavailable on this tenant; importing columns without path."
      );
      const data = await gql<{ assets: ColAsset[] }>(buildQuery(false), {
        ids: columnIds,
        attrLimit: 20,
        idsLimit: columnIds.length,
      });
      assets = data.assets;
    } else {
      throw err;
    }
  }

  return assets.map((a) => {
    const descAttr = a.stringAttributes.find((sa) => {
      const n = sa.type?.name?.toLowerCase() ?? "";
      return n === "description" || n === "definition";
    });
    const dataTypeAttr = a.stringAttributes.find((sa) => {
      const n = sa.type?.name?.toLowerCase() ?? "";
      return (
        n === "technical data type" ||
        n === "data type" ||
        n === "datatype" ||
        n === "type"
      );
    });
    const dataType = dataTypeAttr
      ? stripHtml(dataTypeAttr.stringValue).trim() || null
      : a.type?.name ?? null;
    return {
      id: a.id,
      name: a.displayName,
      path: toDottedPath(a.fullName ?? null),
      dataType,
      description: descAttr ? stripHtml(descAttr.stringValue) : null,
    };
  });
}

// Convert Collibra's `>`-separated fullName into SQL dot notation, e.g.
//   "redshift-prd-prod > prod > schema > table > col(column)"
// becomes "redshift-prd-prod.prod.schema.table.col". The trailing "(column)"
// asset-type hint is stripped; whitespace around separators is collapsed.
export function toDottedPath(fullName: string | null): string | null {
  if (!fullName) return null;
  return fullName
    .replace(/\s*\([^)]*\)\s*$/, "")
    .split(">")
    .map((p) => p.trim())
    .filter(Boolean)
    .join(".");
}

export async function getAssetDetails(
  assetId: string,
  opts: { relationsLimit?: number } = {}
): Promise<CollibraAssetDetails | null> {
  const query = `
    query GetAssetDetails($assetIds: [UUID!]!, $attributesLimit: Int!, $relationsLimit: Int!) {
      assets(where: { id: { in: $assetIds } }, limit: 1) {
        id
        displayName
        type { name }
        domain { name }
        status { name }
        stringAttributes(limit: $attributesLimit) {
          stringValue
          type { name }
        }
        numericAttributes(limit: $attributesLimit) {
          numericValue
          type { name }
        }
        booleanAttributes(limit: $attributesLimit) {
          booleanValue
          type { name }
        }
        dateAttributes(limit: $attributesLimit) {
          dateValue
          type { name }
        }
        outgoingRelations(order: { id: asc }, limit: $relationsLimit) {
          type { id role }
          target {
            id
            displayName
            type { name }
            status { name }
          }
        }
        incomingRelations(order: { id: asc }, limit: $relationsLimit) {
          type { id role }
          source {
            id
            displayName
            type { name }
            status { name }
          }
        }
      }
    }
  `;
  const data = await gql<{ assets: CollibraAssetDetails[] }>(query, {
    assetIds: [assetId],
    attributesLimit: 100,
    relationsLimit: opts.relationsLimit ?? 50,
  });
  return data.assets[0] ?? null;
}

const HTML_ENTITIES: Record<string, string> = {
  amp: "&",
  lt: "<",
  gt: ">",
  quot: '"',
  apos: "'",
  nbsp: " ",
};

function decodeHtmlEntities(s: string): string {
  return s
    .replace(/&#(\d+);/g, (_, d) => String.fromCodePoint(Number(d)))
    .replace(/&#x([0-9a-fA-F]+);/g, (_, h) => String.fromCodePoint(parseInt(h, 16)))
    .replace(/&([a-zA-Z]+);/g, (m, name) => HTML_ENTITIES[name.toLowerCase()] ?? m);
}

export function stripHtml(input: string): string {
  if (!input) return "";
  // Bail out quickly if there's no HTML-like markup.
  if (!/[<&]/.test(input)) return input;
  let s = input;
  // Drop script/style blocks entirely.
  s = s.replace(/<(script|style)\b[^>]*>[\s\S]*?<\/\1>/gi, "");
  // Preserve basic block breaks.
  s = s.replace(/<\s*br\s*\/?\s*>/gi, "\n");
  s = s.replace(/<\/\s*(p|div|li|tr|h[1-6])\s*>/gi, "\n");
  s = s.replace(/<\s*li\b[^>]*>/gi, "- ");
  // Remove all remaining tags.
  s = s.replace(/<[^>]+>/g, "");
  s = decodeHtmlEntities(s);
  // Collapse excessive whitespace while preserving paragraph breaks.
  s = s.replace(/[ \t]+\n/g, "\n").replace(/\n{3,}/g, "\n\n");
  return s.trim();
}

function escapeYamlString(s: string): string {
  // Wrap in double quotes; escape embedded backslashes and quotes.
  return `"${s.replace(/\\/g, "\\\\").replace(/"/g, '\\"').replace(/\n/g, "\\n")}"`;
}

function escapeTableCell(s: string | null | undefined): string {
  if (!s) return "";
  return s.replace(/\|/g, "\\|").replace(/\n/g, " ");
}

type Direction = "outgoing" | "incoming";

interface GroupedRelation {
  label: string;
  direction: Direction;
  items: RelatedAsset[];
}

function groupRelations(details: CollibraAssetDetails): GroupedRelation[] {
  const groups = new Map<string, GroupedRelation>();
  const push = (direction: Direction, rel: Relation) => {
    const related = direction === "outgoing" ? rel.target : rel.source;
    if (!rel.type || !related) return;
    const label = rel.type.role || rel.type.name || rel.type.id;
    const key = `${rel.type.id}::${direction}`;
    let group = groups.get(key);
    if (!group) {
      group = { label, direction, items: [] };
      groups.set(key, group);
    }
    group.items.push(related);
  };
  details.outgoingRelations.forEach((r) => push("outgoing", r));
  details.incomingRelations.forEach((r) => push("incoming", r));
  return [...groups.values()].sort((a, b) => {
    if (a.direction !== b.direction) return a.direction === "outgoing" ? -1 : 1;
    return a.label.localeCompare(b.label);
  });
}

export function assetToMarkdown(asset: CollibraAssetDetails, baseUrl: string): string {
  const lines: string[] = [];

  lines.push("---");
  lines.push(`id: ${asset.id}`);
  lines.push(`title: ${escapeYamlString(asset.displayName)}`);
  if (asset.type?.name) lines.push(`type: ${escapeYamlString(asset.type.name)}`);
  if (asset.domain?.name) lines.push(`domain: ${escapeYamlString(asset.domain.name)}`);
  if (asset.status?.name) lines.push(`status: ${escapeYamlString(asset.status.name)}`);
  lines.push("source: collibra");
  lines.push(`source_url: ${escapeYamlString(`${baseUrl}/asset/${asset.id}`)}`);
  lines.push("---");
  lines.push("");
  lines.push(`# ${asset.displayName}`);
  lines.push("");

  // Attributes
  const attrGroups = new Map<string, string[]>();
  const pushAttr = (name: string | undefined, value: string) => {
    const key = name ?? "Untitled";
    const list = attrGroups.get(key) ?? [];
    list.push(value);
    attrGroups.set(key, list);
  };
  asset.stringAttributes.forEach((a) => pushAttr(a.type?.name, stripHtml(a.stringValue)));
  asset.numericAttributes.forEach((a) => pushAttr(a.type?.name, String(a.numericValue)));
  asset.booleanAttributes.forEach((a) => pushAttr(a.type?.name, String(a.booleanValue)));
  asset.dateAttributes.forEach((a) => pushAttr(a.type?.name, a.dateValue));

  if (attrGroups.size > 0) {
    lines.push("## Attributes");
    lines.push("");
    const sortedAttrs = [...attrGroups.entries()].sort((a, b) => a[0].localeCompare(b[0]));
    for (const [name, values] of sortedAttrs) {
      lines.push(`### ${name}`);
      lines.push("");
      for (const v of values) {
        lines.push(v);
      }
      lines.push("");
    }
  }

  const groups = groupRelations(asset);
  if (groups.length > 0) {
    lines.push("## Relations");
    lines.push("");
    const MAX_PER_GROUP = 10;
    for (const group of groups) {
      lines.push(`### ${group.label} (${group.direction})`);
      lines.push("");
      lines.push("| # | Related Asset | Type | Status |");
      lines.push("| --- | --- | --- | --- |");
      const shown = group.items.slice(0, MAX_PER_GROUP);
      shown.forEach((item, i) => {
        lines.push(
          `| ${i + 1} | ${escapeTableCell(item.displayName)} | ${escapeTableCell(item.type?.name)} | ${escapeTableCell(item.status?.name)} |`
        );
      });
      const remaining = group.items.length - shown.length;
      if (remaining > 0) {
        lines.push("");
        lines.push(`_…and ${remaining} more_`);
      }
      lines.push("");
    }
  }

  return lines.join("\n").trimEnd() + "\n";
}

function columnsTable(columns: CollibraColumnInfo[]): string[] {
  const sorted = [...columns].sort((a, b) => a.name.localeCompare(b.name));
  const lines: string[] = [];
  lines.push("| # | Column | Path | Type | Description |");
  lines.push("| --- | --- | --- | --- | --- |");
  sorted.forEach((c, i) => {
    lines.push(
      `| ${i + 1} | ${escapeTableCell(c.name)} | ${escapeTableCell(c.path)} | ${escapeTableCell(c.dataType)} | ${escapeTableCell(c.description)} |`
    );
  });
  return lines;
}

// Render the output port's own attributes/relations, then add one subsection
// per exposed Data Set listing the Data Set's columns.
export function outputPortWithHierarchyToMarkdown(
  port: CollibraAssetDetails,
  hierarchy: PortHierarchy,
  baseUrl: string
): string {
  const base = assetToMarkdown(port, baseUrl);
  if (hierarchy.dataSets.length === 0) return base;

  const sections: string[] = [];
  sections.push(`## Exposed data`);
  sections.push("");
  for (const ds of [...hierarchy.dataSets].sort((a, b) =>
    a.name.localeCompare(b.name)
  )) {
    const typeLabel = ds.type ? ` _(${ds.type})_` : "";
    sections.push(`### ${ds.name}${typeLabel}`);
    sections.push("");
    sections.push(`- Link: ${baseUrl}/asset/${ds.id}`);
    if (ds.columns.length > 0) {
      sections.push(`- Columns: ${ds.columns.length}`);
      sections.push("");
      sections.push(...columnsTable(ds.columns));
    } else {
      sections.push(`- No columns discovered under this data set.`);
      if (ds.availableRelationTypes && ds.availableRelationTypes.length > 0) {
        sections.push(
          `- Related asset types seen: ${ds.availableRelationTypes
            .map((t) => `\`${t}\``)
            .join(", ")}`
        );
        sections.push(
          `- If one of these is your column type, set \`COLLIBRA_COLUMN_TYPES\` on the server and re-import.`
        );
      }
    }
    sections.push("");
  }
  return base.trimEnd() + "\n\n" + sections.join("\n").trimEnd() + "\n";
}

// Kept for callers that already have a flat column list.
export function outputPortWithColumnsToMarkdown(
  port: CollibraAssetDetails,
  columns: CollibraColumnInfo[],
  baseUrl: string
): string {
  const base = assetToMarkdown(port, baseUrl);
  if (columns.length === 0) return base;
  const lines = [
    "",
    `## Columns (${columns.length})`,
    "",
    ...columnsTable(columns),
    "",
  ];
  return base.trimEnd() + "\n\n" + lines.join("\n").trimEnd() + "\n";
}

// Append an output-ports summary to the data-product markdown (link-only —
// each port gets its own full Markdown doc elsewhere).
export function dataProductWithPortsToMarkdown(
  dp: CollibraAssetDetails,
  ports: Array<{ details: CollibraAssetDetails; columnCount: number }>,
  baseUrl: string
): string {
  const base = assetToMarkdown(dp, baseUrl);
  if (ports.length === 0) return base;
  const sorted = [...ports].sort((a, b) =>
    a.details.displayName.localeCompare(b.details.displayName)
  );
  const lines: string[] = [];
  lines.push("");
  lines.push(`## Output Ports (${ports.length})`);
  lines.push("");
  lines.push("| # | Output Port | Columns | Link |");
  lines.push("| --- | --- | --- | --- |");
  sorted.forEach((p, i) => {
    lines.push(
      `| ${i + 1} | ${escapeTableCell(p.details.displayName)} | ${p.columnCount} | ${baseUrl}/asset/${p.details.id} |`
    );
  });
  lines.push("");
  return base.trimEnd() + "\n\n" + lines.join("\n").trimEnd() + "\n";
}

export async function getCollibraBaseUrl(): Promise<string> {
  return (await readConfig()).baseUrl;
}

export function resetCollibraTokenCache(): void {
  cachedToken = null;
}
