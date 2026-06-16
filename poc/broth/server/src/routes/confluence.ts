import { Hono } from "hono";
import {
  ConfluenceApiError,
  ConfluenceNotConfiguredError,
  getPage,
  parsePageId,
  searchPages,
} from "../services/confluence.js";

export const confluenceRoutes = new Hono();

function handleError(err: unknown) {
  if (err instanceof ConfluenceNotConfiguredError) {
    return {
      status: 503 as const,
      body: { error: err.message, code: "not_configured" as const },
    };
  }
  if (err instanceof ConfluenceApiError) {
    const status = err.status === 404 ? 404 : err.status === 400 ? 400 : 502;
    return { status: status as 400 | 404 | 502, body: { error: err.message } };
  }
  const message = err instanceof Error ? err.message : String(err);
  console.error("[confluence] unexpected error:", message);
  return { status: 500 as const, body: { error: "Internal server error" } };
}

confluenceRoutes.get("/search", async (c) => {
  try {
    const q = c.req.query("q") ?? "";
    const limitParam = c.req.query("limit");
    const limit = limitParam ? Math.max(1, Math.min(parseInt(limitParam, 10) || 25, 50)) : 25;
    if (!q.trim()) return c.json([]);
    const results = await searchPages(q, limit);
    return c.json(results);
  } catch (err) {
    const { status, body } = handleError(err);
    return c.json(body, status);
  }
});

confluenceRoutes.get("/pages/:id", async (c) => {
  try {
    const pageId = parsePageId(c.req.param("id"));
    const page = await getPage(pageId);
    return c.json({
      id: page.id,
      title: page.title,
      spaceKey: page.spaceKey,
      spaceName: page.spaceName,
      url: page.url,
    });
  } catch (err) {
    const { status, body } = handleError(err);
    return c.json(body, status);
  }
});
