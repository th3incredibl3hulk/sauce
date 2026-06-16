import { and, eq } from "drizzle-orm";
import { db } from "../db/index.js";
import { documents, projectKbItems } from "../db/schema.js";
import { getOrCreateDraftVersion, hashContent } from "./kb-versions.js";
import {
  assetToMarkdown,
  dataProductWithPortsToMarkdown,
  discoverPortHierarchy,
  findOutputPortIds,
  getAssetDetails,
  getCollibraBaseUrl,
  listDataProductAssets,
  listGlossaryAssets,
  outputPortWithHierarchyToMarkdown,
  type CollibraAssetDetails,
  type PortHierarchy,
} from "./collibra.js";
import {
  getDescendantsWithParents,
  getPage,
  pageToMarkdown,
  type ConfluencePage,
} from "./confluence.js";

export type KbUploadOrigin =
  | "linked_file"
  | "linked_folder"
  | "local_md"
  | "confluence_page"
  | "collibra_glossary"
  | "collibra_data_product";

export interface KbUploadInput {
  originalName: string;
  content: string;
  mimeType?: string;
}

export interface KbUploadResult {
  itemId: string;
  documentId: string;
  folderPath: string | null;
  origin: KbUploadOrigin;
  createdAt: Date;
  originalName: string;
  mimeType: string;
  sizeBytes: number;
}

export interface UploadKbFilesOptions {
  projectId: string;
  files: KbUploadInput[];
  folderPath?: string | null;
  origin?: KbUploadOrigin;
  // If omitted, the project's open draft is used (created on demand). Callers
  // that sync many files (import jobs) should resolve the version once up-front
  // and pass it explicitly so every batch lands in the same draft.
  versionId?: string;
}

// Shared pipeline: one document per file, one project_kb_items row linking
// the project's draft version to the document. Skips (versionId, documentId)
// duplicates — returned in `skipped` so callers can surface that to users.
export async function uploadKbFiles({
  projectId,
  files,
  folderPath = null,
  origin,
  versionId,
}: UploadKbFilesOptions): Promise<{
  uploaded: KbUploadResult[];
  skipped: { originalName: string; reason: string }[];
  versionId: string;
}> {
  const resolvedOrigin: KbUploadOrigin =
    origin ?? (folderPath ? "linked_folder" : "linked_file");

  const draftId =
    versionId ?? (await getOrCreateDraftVersion(projectId)).id;

  const uploaded: KbUploadResult[] = [];
  const skipped: { originalName: string; reason: string }[] = [];

  for (const file of files) {
    const content = file.content ?? "";
    const [doc] = await db
      .insert(documents)
      .values({
        filename: file.originalName.replace(/[^\w.\-]/g, "_"),
        originalName: file.originalName,
        mimeType: file.mimeType || "text/markdown",
        sizeBytes: Buffer.byteLength(content, "utf-8"),
        content,
        contentHash: hashContent(content),
      })
      .returning();

    const existing = await db
      .select({ id: projectKbItems.id })
      .from(projectKbItems)
      .where(
        and(
          eq(projectKbItems.versionId, draftId),
          eq(projectKbItems.documentId, doc.id)
        )
      )
      .limit(1);
    if (existing.length > 0) {
      skipped.push({
        originalName: file.originalName,
        reason: "already linked to draft version",
      });
      continue;
    }

    const [item] = await db
      .insert(projectKbItems)
      .values({
        projectId,
        versionId: draftId,
        documentId: doc.id,
        folderPath,
        origin: resolvedOrigin,
      })
      .returning();
    uploaded.push({
      itemId: item.id,
      documentId: item.documentId,
      folderPath: item.folderPath,
      origin: item.origin as KbUploadOrigin,
      createdAt: item.createdAt,
      originalName: doc.originalName,
      mimeType: doc.mimeType,
      sizeBytes: doc.sizeBytes,
    });
  }

  return { uploaded, skipped, versionId: draftId };
}

export type CollibraKbKind = "glossary" | "data_product";

export interface LinkCollibraAssetOptions {
  projectId: string;
  versionId: string;
  assetId: string;
  kind: CollibraKbKind;
  folderPath: string | null;
  domainId: string;
  domainName: string;
  sourceId?: string | null;
}

export interface LinkCollibraAssetResult {
  status: "uploaded" | "skipped" | "missing";
  assetId: string;
  itemId?: string;
  documentId?: string;
  originalName?: string;
  reason?: string;
}

function slugify(s: string): string {
  return (
    s
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "_")
      .replace(/^_+|_+$/g, "")
      .slice(0, 80) || "asset"
  );
}

interface UpsertCollibraDocOptions {
  assetId: string;
  title: string;
  markdown: string;
}

async function upsertCollibraDoc(
  opts: UpsertCollibraDocOptions
): Promise<{ docId: string; originalName: string }> {
  // Content-addressable: re-sync of an unchanged asset finds the existing row
  // by (sourceId, sourceDocumentId, contentHash) and reuses it. A content
  // change inserts a new row — the old one survives for any published version
  // still pointing at it.
  const hash = hashContent(opts.markdown);
  const existing = await db
    .select({ id: documents.id, originalName: documents.originalName })
    .from(documents)
    .where(
      and(
        eq(documents.sourceId, "collibra"),
        eq(documents.sourceDocumentId, opts.assetId),
        eq(documents.contentHash, hash)
      )
    )
    .limit(1);
  if (existing.length > 0) {
    return { docId: existing[0].id, originalName: existing[0].originalName };
  }
  const [inserted] = await db
    .insert(documents)
    .values({
      filename: `${slugify(opts.title)}.md`,
      originalName: `${opts.title}.md`,
      mimeType: "text/markdown",
      sizeBytes: Buffer.byteLength(opts.markdown, "utf-8"),
      content: opts.markdown,
      contentHash: hash,
      sourceId: "collibra",
      sourceDocumentId: opts.assetId,
    })
    .returning({ id: documents.id, originalName: documents.originalName });
  return { docId: inserted.id, originalName: inserted.originalName };
}

interface LinkKbItemOptions {
  projectId: string;
  versionId: string;
  docId: string;
  folderPath: string | null;
  origin: KbUploadOrigin;
  metadata: Record<string, unknown>;
  sourceId?: string | null;
}

async function linkKbItem(
  opts: LinkKbItemOptions
): Promise<{ itemId: string; alreadyLinked: boolean }> {
  const existing = await db
    .select({ id: projectKbItems.id, sourceId: projectKbItems.sourceId })
    .from(projectKbItems)
    .where(
      and(
        eq(projectKbItems.versionId, opts.versionId),
        eq(projectKbItems.documentId, opts.docId)
      )
    )
    .limit(1);
  if (existing.length > 0) {
    if (opts.sourceId && !existing[0].sourceId) {
      await db
        .update(projectKbItems)
        .set({ sourceId: opts.sourceId })
        .where(eq(projectKbItems.id, existing[0].id));
    }
    return { itemId: existing[0].id, alreadyLinked: true };
  }
  const [item] = await db
    .insert(projectKbItems)
    .values({
      projectId: opts.projectId,
      versionId: opts.versionId,
      documentId: opts.docId,
      folderPath: opts.folderPath,
      origin: opts.origin,
      metadata: opts.metadata,
      sourceId: opts.sourceId ?? null,
    })
    .returning();
  return { itemId: item.id, alreadyLinked: false };
}

// Fetch-or-reuse a single Collibra asset as a KB document and link it to the project.
// Used for Glossary assets. Data products go through linkCollibraDataProduct
// (which creates child docs for output ports + columns).
export async function linkCollibraAsset(
  opts: LinkCollibraAssetOptions
): Promise<LinkCollibraAssetResult> {
  const { projectId, versionId, assetId, kind, folderPath, domainId, domainName, sourceId } = opts;

  const details = await getAssetDetails(assetId);
  if (!details) {
    return { status: "missing", assetId, reason: "asset not found" };
  }

  const baseUrl = await getCollibraBaseUrl();
  const origin: KbUploadOrigin =
    kind === "glossary" ? "collibra_glossary" : "collibra_data_product";
  const markdown = assetToMarkdown(details, baseUrl);
  const title = details.displayName || assetId;

  const { docId, originalName } = await upsertCollibraDoc({
    assetId,
    title,
    markdown,
  });

  const { itemId, alreadyLinked } = await linkKbItem({
    projectId,
    versionId,
    docId,
    folderPath,
    origin,
    sourceId,
    metadata: {
      source: "collibra",
      kind,
      domainId,
      domainName,
      assetId,
      assetType: details.type?.name ?? null,
      assetUrl: `${baseUrl}/asset/${assetId}`,
      isRoot: true,
    },
  });

  if (alreadyLinked) {
    return {
      status: "skipped",
      assetId,
      documentId: docId,
      originalName,
      reason: "already linked to project",
    };
  }
  return { status: "uploaded", assetId, itemId, documentId: docId, originalName };
}

// Ingest a Data Product plus its output ports (as child docs) and each port's
// columns (rendered inline in the port's Markdown with path + description).
// Returns one result per created/skipped item (DP + ports).
export async function linkCollibraDataProduct(
  opts: LinkCollibraAssetOptions
): Promise<LinkCollibraAssetResult[]> {
  const { projectId, versionId, assetId, folderPath, domainId, domainName, sourceId } = opts;
  const baseUrl = await getCollibraBaseUrl();
  const results: LinkCollibraAssetResult[] = [];

  const dp = await getAssetDetails(assetId, { relationsLimit: 200 });
  if (!dp) {
    return [{ status: "missing", assetId, reason: "asset not found" }];
  }

  // Fetch output ports + their columns in parallel. Any port-level failure is
  // logged and silently skipped — we still import the Data Product itself.
  let portIds: string[] = [];
  try {
    portIds = findOutputPortIds(dp);
  } catch (err) {
    console.warn(
      `[collibra] output-port discovery failed for ${assetId}: ${
        err instanceof Error ? err.message : String(err)
      }`
    );
  }
  const portBundles = await Promise.all(
    portIds.map(async (portId) => {
      try {
        const details = await getAssetDetails(portId, { relationsLimit: 200 });
        if (!details) return null;
        let hierarchy: PortHierarchy = { dataSets: [] };
        try {
          hierarchy = await discoverPortHierarchy(details);
        } catch (err) {
          console.warn(
            `[collibra] hierarchy discovery failed for port ${portId}: ${
              err instanceof Error ? err.message : String(err)
            }`
          );
        }
        return { details, hierarchy };
      } catch (err) {
        console.warn(
          `[collibra] failed to fetch output port ${portId}: ${
            err instanceof Error ? err.message : String(err)
          }`
        );
        return null;
      }
    })
  );
  const ports = portBundles.filter(
    (b): b is { details: CollibraAssetDetails; hierarchy: PortHierarchy } =>
      b !== null
  );

  // Count columns across all Data Sets exposed by the port.
  const countColumns = (h: PortHierarchy) =>
    h.dataSets.reduce((acc, d) => acc + d.columns.length, 0);

  // Create the Data Product document with a summary of its output ports.
  const dpMarkdown = dataProductWithPortsToMarkdown(
    dp,
    ports.map((p) => ({ details: p.details, columnCount: countColumns(p.hierarchy) })),
    baseUrl
  );
  const dpTitle = dp.displayName || assetId;
  const dpDoc = await upsertCollibraDoc({
    assetId,
    title: dpTitle,
    markdown: dpMarkdown,
  });
  const dpLink = await linkKbItem({
    projectId,
    versionId,
    docId: dpDoc.docId,
    folderPath,
    origin: "collibra_data_product",
    sourceId,
    metadata: {
      source: "collibra",
      kind: "data_product",
      domainId,
      domainName,
      assetId,
      assetType: dp.type?.name ?? null,
      assetUrl: `${baseUrl}/asset/${assetId}`,
      isRoot: true,
      rootAssetId: assetId,
    },
  });
  results.push({
    status: dpLink.alreadyLinked ? "skipped" : "uploaded",
    assetId,
    itemId: dpLink.itemId,
    documentId: dpDoc.docId,
    originalName: dpDoc.originalName,
    reason: dpLink.alreadyLinked ? "already linked to project" : undefined,
  });

  // Create a child doc per output port, embedding its Data Set / Table
  // hierarchy + columns inline.
  for (const port of ports) {
    const portMarkdown = outputPortWithHierarchyToMarkdown(
      port.details,
      port.hierarchy,
      baseUrl
    );
    const portTitle = port.details.displayName || port.details.id;
    const portDoc = await upsertCollibraDoc({
      assetId: port.details.id,
      title: portTitle,
      markdown: portMarkdown,
    });
    const portLink = await linkKbItem({
      projectId,
      versionId,
      docId: portDoc.docId,
      folderPath,
      origin: "collibra_data_product",
      sourceId,
      metadata: {
        source: "collibra",
        kind: "data_product",
        domainId,
        domainName,
        assetId: port.details.id,
        assetType: port.details.type?.name ?? null,
        assetUrl: `${baseUrl}/asset/${port.details.id}`,
        isRoot: false,
        rootAssetId: assetId,
        parentAssetId: assetId,
        columnCount: countColumns(port.hierarchy),
      },
    });
    results.push({
      status: portLink.alreadyLinked ? "skipped" : "uploaded",
      assetId: port.details.id,
      itemId: portLink.itemId,
      documentId: portDoc.docId,
      originalName: portDoc.originalName,
      reason: portLink.alreadyLinked ? "already linked to project" : undefined,
    });
  }

  return results;
}

// ---------- High-level async importers used by source-import-worker ----------

export interface ImportProgressEvent {
  progress: number; // 0-100
  stage: string;
  docsCreated: number;
  docsSkipped: number;
}

export type ImportProgressCallback = (e: ImportProgressEvent) => Promise<void> | void;

export interface ImportResult {
  docsCreated: number;
  docsSkipped: number;
  docsUpdated: number;
}

export interface RunConfluenceImportOptions {
  projectId: string;
  sourceId: string;
  rootPageId: string;
  includeChildren: boolean;
  signal: AbortSignal;
  isCancelRequested: () => Promise<boolean>;
  onProgress: ImportProgressCallback;
}

function slugifyBasic(s: string): string {
  return (
    s
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "_")
      .replace(/^_+|_+$/g, "")
      .slice(0, 80) || "page"
  );
}

export async function runConfluenceImport(
  opts: RunConfluenceImportOptions
): Promise<ImportResult> {
  const { projectId, sourceId, rootPageId, includeChildren, signal, isCancelRequested, onProgress } = opts;
  let created = 0;
  let skipped = 0;
  const draft = await getOrCreateDraftVersion(projectId);

  await onProgress({ progress: 2, stage: "fetching root page", docsCreated: 0, docsSkipped: 0 });
  const root = await getPage(rootPageId);

  interface PageInfo {
    page: ConfluencePage;
    isRoot: boolean;
    rootPageId: string;
    parentPageId: string | null;
  }
  const pagesById = new Map<string, PageInfo>();
  pagesById.set(root.id, { page: root, isRoot: true, rootPageId: root.id, parentPageId: null });

  if (includeChildren) {
    await onProgress({ progress: 5, stage: "listing descendants", docsCreated: 0, docsSkipped: 0 });
    const pairs = await getDescendantsWithParents(rootPageId);
    for (const { page, parentId } of pairs) {
      if (pagesById.has(page.id)) continue;
      pagesById.set(page.id, {
        page,
        isRoot: false,
        rootPageId: root.id,
        parentPageId: parentId,
      });
    }
  }

  const allPages = [...pagesById.values()];
  const total = allPages.length;
  let done = 0;

  for (const info of allPages) {
    if (signal.aborted || (await isCancelRequested())) break;
    const page = info.page;

    const markdown = pageToMarkdown(page);
    const hash = hashContent(markdown);
    const existingDoc = await db
      .select({ id: documents.id })
      .from(documents)
      .where(
        and(
          eq(documents.sourceId, "confluence"),
          eq(documents.sourceDocumentId, page.id),
          eq(documents.contentHash, hash)
        )
      )
      .limit(1);

    let docId: string;
    if (existingDoc.length > 0) {
      docId = existingDoc[0].id;
    } else {
      const [inserted] = await db
        .insert(documents)
        .values({
          filename: `${slugifyBasic(page.title)}.md`,
          originalName: `${page.title}.md`,
          mimeType: "text/markdown",
          sizeBytes: Buffer.byteLength(markdown, "utf-8"),
          content: markdown,
          contentHash: hash,
          sourceId: "confluence",
          sourceDocumentId: page.id,
        })
        .returning({ id: documents.id });
      docId = inserted.id;
    }

    const folderPath = page.spaceName ?? page.spaceKey ?? null;
    const link = await linkKbItem({
      projectId,
      versionId: draft.id,
      docId,
      folderPath,
      origin: "confluence_page",
      sourceId,
      metadata: {
        source: "confluence",
        confluencePageId: page.id,
        confluenceParentPageId: info.parentPageId,
        confluenceRootPageId: info.rootPageId,
        confluenceSpaceKey: page.spaceKey ?? null,
        confluenceUrl: page.url ?? null,
        isRoot: info.isRoot,
      },
    });
    if (link.alreadyLinked) skipped += 1;
    else created += 1;

    done += 1;
    const progress = Math.min(5 + Math.round((done / Math.max(total, 1)) * 90), 95);
    await onProgress({
      progress,
      stage: `importing page ${done}/${total}`,
      docsCreated: created,
      docsSkipped: skipped,
    });
  }

  return { docsCreated: created, docsSkipped: skipped, docsUpdated: 0 };
}

export interface RunCollibraImportOptions {
  projectId: string;
  sourceId: string;
  kind: CollibraKbKind;
  domainId: string;
  domainName: string;
  assetIds?: string[] | null;
  signal: AbortSignal;
  isCancelRequested: () => Promise<boolean>;
  onProgress: ImportProgressCallback;
}

export async function runCollibraImport(
  opts: RunCollibraImportOptions
): Promise<ImportResult> {
  const {
    projectId,
    sourceId,
    kind,
    domainId,
    domainName,
    signal,
    isCancelRequested,
    onProgress,
  } = opts;

  let created = 0;
  let skipped = 0;
  const draft = await getOrCreateDraftVersion(projectId);

  let assetIds = opts.assetIds?.filter(Boolean) ?? [];
  if (assetIds.length === 0) {
    await onProgress({ progress: 2, stage: "listing domain assets", docsCreated: 0, docsSkipped: 0 });
    let cursor: string | undefined;
    const all: string[] = [];
    while (true) {
      if (signal.aborted || (await isCancelRequested())) break;
      const page =
        kind === "glossary"
          ? await listGlossaryAssets(domainId, { cursor, limit: 200 })
          : await listDataProductAssets(domainId, { cursor, limit: 200 });
      for (const a of page.items) all.push(a.id);
      if (!page.nextCursor) break;
      cursor = page.nextCursor;
    }
    assetIds = all;
  }

  const total = assetIds.length;
  let done = 0;
  for (const assetId of assetIds) {
    if (signal.aborted || (await isCancelRequested())) break;
    const resList =
      kind === "data_product"
        ? await linkCollibraDataProduct({
            projectId,
            versionId: draft.id,
            assetId,
            kind,
            folderPath: domainName || null,
            domainId,
            domainName,
            sourceId,
          })
        : [
            await linkCollibraAsset({
              projectId,
              versionId: draft.id,
              assetId,
              kind,
              folderPath: domainName || null,
              domainId,
              domainName,
              sourceId,
            }),
          ];
    for (const res of resList) {
      if (res.status === "uploaded") created += 1;
      else skipped += 1;
    }

    done += 1;
    const progress = Math.min(5 + Math.round((done / Math.max(total, 1)) * 90), 95);
    await onProgress({
      progress,
      stage: `importing asset ${done}/${total}`,
      docsCreated: created,
      docsSkipped: skipped,
    });
  }

  return { docsCreated: created, docsSkipped: skipped, docsUpdated: 0 };
}
