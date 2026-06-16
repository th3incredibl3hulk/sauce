import TurndownService from "turndown";
import { getConfluenceConfig } from "./credentials.js";

export class ConfluenceNotConfiguredError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "ConfluenceNotConfiguredError";
  }
}

export class ConfluenceApiError extends Error {
  readonly status: number;
  constructor(message: string, status: number) {
    super(message);
    this.name = "ConfluenceApiError";
    this.status = status;
  }
}

export interface ConfluencePage {
  id: string;
  title: string;
  spaceKey?: string;
  spaceName?: string;
  url?: string;
  version?: number;
  updatedAt?: string;
  bodyHtml: string;
}

interface ConfluenceConfig {
  baseUrl: string;
  email: string;
  apiToken: string;
}

async function readConfig(): Promise<ConfluenceConfig> {
  return getConfluenceConfig();
}

export async function getConfluenceBaseUrl(): Promise<string> {
  return (await readConfig()).baseUrl;
}

export function parsePageId(input: string): string {
  const trimmed = input.trim();
  const match = trimmed.match(/\/pages\/(\d+)/);
  if (match) return match[1];
  if (/^\d+$/.test(trimmed)) return trimmed;
  throw new ConfluenceApiError(
    `"${input}" is not a valid Confluence page ID or URL`,
    400
  );
}

async function confluenceFetch(path: string, init?: RequestInit): Promise<Response> {
  const cfg = await readConfig();
  const headers = new Headers(init?.headers);
  const encoded = Buffer.from(`${cfg.email}:${cfg.apiToken}`).toString("base64");
  headers.set("Authorization", `Basic ${encoded}`);
  if (!headers.has("Accept")) headers.set("Accept", "application/json");
  const res = await fetch(`${cfg.baseUrl}${path}`, { ...init, headers });
  if (!res.ok) {
    const text = await res.text();
    throw new ConfluenceApiError(
      `Confluence ${init?.method ?? "GET"} ${path} failed: HTTP ${res.status} ${text.slice(0, 300)}`,
      res.status
    );
  }
  return res;
}

interface ConfluenceApiPage {
  id: string;
  title: string;
  body?: { storage?: { value?: string } };
  space?: { key?: string; name?: string };
  version?: { number?: number; when?: string };
  _links?: { webui?: string; tinyui?: string };
}

function toPage(raw: ConfluenceApiPage, baseUrl: string): ConfluencePage {
  const webui = raw._links?.webui;
  return {
    id: raw.id,
    title: raw.title,
    spaceKey: raw.space?.key,
    spaceName: raw.space?.name,
    url: webui ? `${baseUrl}${webui}` : undefined,
    version: raw.version?.number,
    updatedAt: raw.version?.when,
    bodyHtml: raw.body?.storage?.value ?? "",
  };
}

export async function getPage(pageId: string): Promise<ConfluencePage> {
  const cfg = await readConfig();
  const params = new URLSearchParams({ expand: "body.storage,version,space" });
  const res = await confluenceFetch(`/rest/api/content/${pageId}?${params}`);
  const raw = (await res.json()) as ConfluenceApiPage;
  return toPage(raw, cfg.baseUrl);
}

export interface ConfluenceSearchResult {
  id: string;
  title: string;
  spaceKey?: string;
  spaceName?: string;
  url?: string;
  excerpt?: string;
}

function stripHtmlLite(s: string): string {
  return s
    .replace(/@@@hl@@@|@@@endhl@@@/g, "")
    .replace(/<[^>]+>/g, "")
    .replace(/&nbsp;/g, " ")
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&#(\d+);/g, (_, d) => String.fromCodePoint(Number(d)))
    .replace(/\s+/g, " ")
    .trim();
}

export async function searchPages(
  query: string,
  limit = 25
): Promise<ConfluenceSearchResult[]> {
  const cfg = await readConfig();
  const trimmed = query.trim();
  if (!trimmed) return [];
  const escaped = trimmed.replace(/"/g, '\\"');
  // Use /rest/api/search (not /content/search) so results are relevance-ranked
  // the same way the Confluence UI search ranks them.
  const cql = `siteSearch ~ "${escaped}" AND type = "page"`;
  const params = new URLSearchParams({
    cql,
    limit: String(Math.max(1, Math.min(limit, 50))),
  });
  const res = await confluenceFetch(`/rest/api/search?${params}`);
  const data = (await res.json()) as {
    results: {
      content?: ConfluenceApiPage;
      title?: string;
      excerpt?: string;
      url?: string;
      resultGlobalContainer?: { title?: string; displayUrl?: string };
    }[];
  };
  return (data.results ?? [])
    .filter((r) => r.content)
    .map((r) => {
      const content = r.content!;
      const displayTitle = stripHtmlLite(r.title ?? content.title);
      const spaceName =
        r.resultGlobalContainer?.title ?? content.space?.name;
      return {
        id: content.id,
        title: displayTitle,
        spaceKey: content.space?.key,
        spaceName,
        url: r.url ? `${cfg.baseUrl}${r.url}` : undefined,
        excerpt: r.excerpt ? stripHtmlLite(r.excerpt) : undefined,
      };
    });
}

export async function getDescendantsWithParents(
  pageId: string
): Promise<Array<{ page: ConfluencePage; parentId: string }>> {
  const cfg = await readConfig();
  const out: Array<{ page: ConfluencePage; parentId: string }> = [];
  const queue: string[] = [pageId];
  const seen = new Set<string>([pageId]);
  while (queue.length > 0) {
    const current = queue.shift()!;
    let start = 0;
    const limit = 25;
    while (true) {
      const params = new URLSearchParams({
        expand: "body.storage,version,space",
        start: String(start),
        limit: String(limit),
      });
      const res = await confluenceFetch(
        `/rest/api/content/${current}/child/page?${params}`
      );
      const data = (await res.json()) as {
        results: ConfluenceApiPage[];
        size?: number;
      };
      const results = data.results ?? [];
      for (const child of results) {
        if (seen.has(child.id)) continue;
        seen.add(child.id);
        out.push({ page: toPage(child, cfg.baseUrl), parentId: current });
        queue.push(child.id);
      }
      if (results.length === 0) break;
      start += limit;
      if (data.size !== undefined && start >= data.size) break;
    }
  }
  return out;
}

export async function getDescendants(pageId: string): Promise<ConfluencePage[]> {
  const pairs = await getDescendantsWithParents(pageId);
  return pairs.map((p) => p.page);
}

let turndown: TurndownService | null = null;
function getTurndown(): TurndownService {
  if (!turndown) {
    turndown = new TurndownService({
      headingStyle: "atx",
      codeBlockStyle: "fenced",
      bulletListMarker: "-",
    });
    turndown.remove(["img"]);
  }
  return turndown;
}

function escapeYamlString(s: string): string {
  return `"${s.replace(/\\/g, "\\\\").replace(/"/g, '\\"').replace(/\n/g, "\\n")}"`;
}

export function pageToMarkdown(page: ConfluencePage): string {
  const body = getTurndown().turndown(page.bodyHtml || "").trim();
  const lines: string[] = ["---"];
  lines.push(`id: ${page.id}`);
  lines.push(`title: ${escapeYamlString(page.title)}`);
  lines.push("source: confluence");
  if (page.spaceKey) lines.push(`space_key: ${escapeYamlString(page.spaceKey)}`);
  if (page.spaceName) lines.push(`space_name: ${escapeYamlString(page.spaceName)}`);
  if (page.url) lines.push(`source_url: ${escapeYamlString(page.url)}`);
  if (page.updatedAt) lines.push(`updated_at: ${escapeYamlString(page.updatedAt)}`);
  lines.push("---");
  lines.push("");
  lines.push(`# ${page.title}`);
  lines.push("");
  lines.push(body);
  lines.push("");
  return lines.join("\n");
}
