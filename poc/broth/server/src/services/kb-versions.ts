import { and, eq, sql } from "drizzle-orm";
import { createHash } from "node:crypto";
import { db } from "../db/index.js";
import {
  projects,
  projectKbItems,
  projectKbVersions,
} from "../db/schema.js";

export type ProjectKbVersion = typeof projectKbVersions.$inferSelect;

export function hashContent(content: string): string {
  return createHash("sha256")
    .update(content ?? "", "utf8")
    .digest("hex");
}

// Returns the project's open draft, creating one if none exists. When a new
// draft is created it is forked from the current default: every project_kb_items
// row from the default version is cloned into the draft (same documentId — no
// content duplication, only metadata rows).
export async function getOrCreateDraftVersion(
  projectId: string
): Promise<ProjectKbVersion> {
  const existing = await db
    .select()
    .from(projectKbVersions)
    .where(
      and(
        eq(projectKbVersions.projectId, projectId),
        eq(projectKbVersions.status, "draft")
      )
    )
    .limit(1);
  if (existing.length > 0) return existing[0];

  const [project] = await db
    .select({ defaultVersionId: projects.defaultVersionId })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project) throw new Error(`project ${projectId} not found`);

  const label = await nextVersionLabel(projectId);
  const [draft] = await db
    .insert(projectKbVersions)
    .values({
      projectId,
      label,
      status: "draft",
      parentVersionId: project.defaultVersionId ?? null,
    })
    .returning();

  if (project.defaultVersionId) {
    await cloneItemsIntoVersion(projectId, project.defaultVersionId, draft.id);
  }

  return draft;
}

export async function cloneItemsIntoVersion(
  projectId: string,
  fromVersionId: string,
  toVersionId: string
): Promise<void> {
  await db.execute(sql`
    INSERT INTO project_kb_items
      (project_id, version_id, document_id, source_id, folder_path, origin, metadata)
    SELECT ${projectId}, ${toVersionId}, document_id, source_id, folder_path, origin, metadata
    FROM project_kb_items
    WHERE version_id = ${fromVersionId}
    ON CONFLICT (version_id, document_id) DO NOTHING
  `);
}

// Pick the next label "v{N}" where N is one more than the highest v-prefixed
// integer label currently on this project. Falls back to v1 if none exist.
async function nextVersionLabel(projectId: string): Promise<string> {
  const existing = await db
    .select({ label: projectKbVersions.label })
    .from(projectKbVersions)
    .where(eq(projectKbVersions.projectId, projectId));
  let maxN = 0;
  for (const row of existing) {
    const m = /^v(\d+)$/.exec(row.label);
    if (m) {
      const n = Number(m[1]);
      if (n > maxN) maxN = n;
    }
  }
  return `v${maxN + 1}`;
}

// Publishes a draft: flips its status, stamps publishedAt, and points the
// project's defaultVersionId at it. The previous default stays as-is
// (published) so URLs referring to it keep working.
export async function publishVersion(
  projectId: string,
  versionId: string
): Promise<ProjectKbVersion> {
  const [version] = await db
    .select()
    .from(projectKbVersions)
    .where(
      and(
        eq(projectKbVersions.id, versionId),
        eq(projectKbVersions.projectId, projectId)
      )
    );
  if (!version) throw new Error(`version ${versionId} not found`);
  if (version.status === "archived") {
    throw new Error(`cannot publish archived version`);
  }

  const now = new Date();
  const [updated] = await db
    .update(projectKbVersions)
    .set({
      status: "published",
      publishedAt: version.publishedAt ?? now,
      updatedAt: now,
    })
    .where(eq(projectKbVersions.id, versionId))
    .returning();

  await db
    .update(projects)
    .set({ defaultVersionId: versionId, updatedAt: now })
    .where(eq(projects.id, projectId));

  return updated;
}

// Resolves a caller-supplied version spec (label or uuid, or undefined meaning
// "default") to a concrete version row belonging to the project. Returns null
// if the project has no default version yet and no spec was provided.
export async function resolveVersion(
  projectId: string,
  spec?: string | null
): Promise<ProjectKbVersion | null> {
  if (!spec) {
    const [project] = await db
      .select({ defaultVersionId: projects.defaultVersionId })
      .from(projects)
      .where(eq(projects.id, projectId));
    if (!project || !project.defaultVersionId) return null;
    const [v] = await db
      .select()
      .from(projectKbVersions)
      .where(eq(projectKbVersions.id, project.defaultVersionId));
    return v ?? null;
  }

  const uuidLike = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  if (uuidLike.test(spec)) {
    const [v] = await db
      .select()
      .from(projectKbVersions)
      .where(
        and(
          eq(projectKbVersions.id, spec),
          eq(projectKbVersions.projectId, projectId)
        )
      );
    return v ?? null;
  }

  const [v] = await db
    .select()
    .from(projectKbVersions)
    .where(
      and(
        eq(projectKbVersions.projectId, projectId),
        eq(projectKbVersions.label, spec)
      )
    );
  return v ?? null;
}

// Removes a draft's row pointing at a given document. Used by admin MCP
// delete_file and by sync deletions.
export async function removeItemFromVersion(
  versionId: string,
  documentId: string
): Promise<void> {
  await db
    .delete(projectKbItems)
    .where(
      and(
        eq(projectKbItems.versionId, versionId),
        eq(projectKbItems.documentId, documentId)
      )
    );
}
