import { Hono } from "hono";
import { eq, and, isNotNull } from "drizzle-orm";
import { db } from "../db/index.js";
import { marketplaceSettings, skills, skillVersions } from "../db/schema.js";
import {
  handleInfoRefs,
  handleUploadPack,
  materializeVersion,
} from "../services/skill-git.js";

export const marketplaceRoutes = new Hono();

async function getSettings() {
  const [row] = await db.select().from(marketplaceSettings);
  if (row) return row;
  const [created] = await db
    .insert(marketplaceSettings)
    .values({ id: "singleton" })
    .returning();
  return created;
}

function baseUrl(c: { req: { header: (k: string) => string | undefined; url: string } }): string {
  const host = c.req.header("host") ?? "localhost:3000";
  const proto = c.req.header("x-forwarded-proto") ?? "http";
  return `${proto}://${host}`;
}

marketplaceRoutes.get("/settings", async (c) => {
  const s = await getSettings();
  const url = s.enabled ? `${baseUrl(c)}/marketplace/marketplace.json` : null;
  return c.json({ ...s, marketplaceUrl: url });
});

marketplaceRoutes.put("/settings", async (c) => {
  const body = await c.req.json<{
    enabled?: boolean;
    marketplaceName?: string;
    description?: string | null;
    ownerName?: string | null;
    ownerEmail?: string | null;
  }>();
  const existing = await getSettings();
  const patch: Record<string, unknown> = { updatedAt: new Date() };
  if (body.enabled !== undefined) patch.enabled = body.enabled;
  if (body.marketplaceName !== undefined) patch.marketplaceName = body.marketplaceName;
  if (body.description !== undefined) patch.description = body.description;
  if (body.ownerName !== undefined) patch.ownerName = body.ownerName;
  if (body.ownerEmail !== undefined) patch.ownerEmail = body.ownerEmail;
  await db.update(marketplaceSettings).set(patch).where(eq(marketplaceSettings.id, existing.id));
  const s = await getSettings();
  const url = s.enabled ? `${baseUrl(c)}/marketplace/marketplace.json` : null;
  return c.json({ ...s, marketplaceUrl: url });
});

// Manifest consumed by Claude Code: /plugin marketplace add <url>
marketplaceRoutes.get("/marketplace.json", async (c) => {
  const s = await getSettings();
  if (!s.enabled) return c.json({ error: "marketplace disabled" }, 404);

  const rows = await db
    .select({
      name: skills.name,
      description: skills.description,
      projectId: skills.projectId,
      version: skillVersions.version,
    })
    .from(skills)
    .innerJoin(skillVersions, eq(skills.latestPublishedVersionId, skillVersions.id))
    .where(and(isNotNull(skills.latestPublishedVersionId)));

  const base = baseUrl(c);
  return c.json({
    name: s.marketplaceName,
    owner: {
      name: s.ownerName ?? "Context Studio",
      ...(s.ownerEmail ? { email: s.ownerEmail } : {}),
    },
    metadata: {
      description: s.description ?? "Skills published from Context Studio",
      version: "1.0.0",
    },
    plugins: rows.map((r) => ({
      name: r.name,
      description: r.description,
      version: r.version,
      source: {
        source: "url",
        url: `${base}/marketplace/git/${r.name}.git`,
      },
      category: "skills",
    })),
  });
});

// Git smart HTTP v2 read-only
async function repoForSlug(slug: string) {
  // Strip trailing .git if included
  const clean = slug.endsWith(".git") ? slug.slice(0, -4) : slug;
  const [skill] = await db.select().from(skills).where(eq(skills.name, clean));
  if (!skill || !skill.latestPublishedVersionId) return null;
  return { skill, versionId: skill.latestPublishedVersionId };
}

marketplaceRoutes.get("/git/:slug/info/refs", async (c) => {
  const s = await getSettings();
  if (!s.enabled) return c.text("marketplace disabled", 404);
  const service = c.req.query("service");
  if (service !== "git-upload-pack") return c.text("only upload-pack supported", 400);

  const match = await repoForSlug(c.req.param("slug"));
  if (!match) return c.text("not found", 404);

  const repoDir = await materializeVersion(match.versionId);
  const body = await handleInfoRefs(repoDir);
  return new Response(new Uint8Array(body), {
    status: 200,
    headers: {
      "content-type": "application/x-git-upload-pack-advertisement",
      "cache-control": "no-cache",
    },
  });
});

marketplaceRoutes.post("/git/:slug/git-upload-pack", async (c) => {
  const s = await getSettings();
  if (!s.enabled) return c.text("marketplace disabled", 404);

  const match = await repoForSlug(c.req.param("slug"));
  if (!match) return c.text("not found", 404);

  const repoDir = await materializeVersion(match.versionId);
  const input = Buffer.from(await c.req.arrayBuffer());
  const body = await handleUploadPack(repoDir, input);
  return new Response(new Uint8Array(body), {
    status: 200,
    headers: {
      "content-type": "application/x-git-upload-pack-result",
      "cache-control": "no-cache",
    },
  });
});
