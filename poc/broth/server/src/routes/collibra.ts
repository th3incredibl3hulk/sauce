import { Hono } from "hono";
import {
  CollibraApiError,
  CollibraNotConfiguredError,
  listGlossaries,
  listGlossaryAssets,
  listDataProductDomains,
  listDataProductAssets,
} from "../services/collibra.js";

export const collibraRoutes = new Hono();

function handleError(err: unknown) {
  if (err instanceof CollibraNotConfiguredError) {
    return { status: 503 as const, body: { error: err.message, code: "not_configured" as const } };
  }
  if (err instanceof CollibraApiError) {
    return { status: 502 as const, body: { error: err.message } };
  }
  const message = err instanceof Error ? err.message : String(err);
  console.error("[collibra] unexpected error:", message);
  return { status: 500 as const, body: { error: "Internal server error" } };
}

collibraRoutes.get("/glossaries", async (c) => {
  try {
    const glossaries = await listGlossaries();
    return c.json(glossaries);
  } catch (err) {
    const { status, body } = handleError(err);
    return c.json(body, status);
  }
});

collibraRoutes.get("/glossaries/:domainId/assets", async (c) => {
  try {
    const domainId = c.req.param("domainId");
    const cursor = c.req.query("cursor") || undefined;
    const limitParam = c.req.query("limit");
    const limit = limitParam ? Math.min(Math.max(parseInt(limitParam, 10) || 200, 1), 500) : 200;
    const result = await listGlossaryAssets(domainId, { cursor, limit });
    return c.json(result);
  } catch (err) {
    const { status, body } = handleError(err);
    return c.json(body, status);
  }
});

collibraRoutes.get("/data-products", async (c) => {
  try {
    const domains = await listDataProductDomains();
    return c.json(domains);
  } catch (err) {
    const { status, body } = handleError(err);
    return c.json(body, status);
  }
});

collibraRoutes.get("/data-products/:domainId/assets", async (c) => {
  try {
    const domainId = c.req.param("domainId");
    const cursor = c.req.query("cursor") || undefined;
    const limitParam = c.req.query("limit");
    const limit = limitParam ? Math.min(Math.max(parseInt(limitParam, 10) || 200, 1), 500) : 200;
    const result = await listDataProductAssets(domainId, { cursor, limit });
    return c.json(result);
  } catch (err) {
    const { status, body } = handleError(err);
    return c.json(body, status);
  }
});
