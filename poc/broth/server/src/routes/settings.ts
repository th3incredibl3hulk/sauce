import { Hono } from "hono";
import {
  getAllIntegrationStatuses,
  saveIntegrationConfig,
  testIntegrationEphemeral,
  type IntegrationProvider,
} from "../services/credentials.js";

export const settingsRoutes = new Hono();

const VALID_PROVIDERS: IntegrationProvider[] = ["confluence", "collibra", "github"];

function parseProvider(raw: string): IntegrationProvider | null {
  return (VALID_PROVIDERS as string[]).includes(raw)
    ? (raw as IntegrationProvider)
    : null;
}

settingsRoutes.get("/integrations", async (c) => {
  try {
    const statuses = await getAllIntegrationStatuses();
    return c.json(statuses);
  } catch (err) {
    console.error("[settings] failed to list integrations:", err);
    return c.json({ error: "Internal server error" }, 500);
  }
});

settingsRoutes.put("/integrations/:provider", async (c) => {
  const provider = parseProvider(c.req.param("provider"));
  if (!provider) return c.json({ error: "Unknown provider" }, 400);
  let body: unknown;
  try {
    body = await c.req.json();
  } catch {
    return c.json({ error: "Invalid JSON body" }, 400);
  }
  // Accept either `{ config: {...}, markVerified?: boolean }` or a bare config
  // object (back-compat) or `null` to delete the row.
  let config: Record<string, unknown> | null;
  let markVerified = false;
  if (body === null) {
    config = null;
  } else if (typeof body === "object" && !Array.isArray(body)) {
    const maybeWrapped = body as Record<string, unknown>;
    if (
      "config" in maybeWrapped &&
      (maybeWrapped.config === null ||
        (typeof maybeWrapped.config === "object" &&
          !Array.isArray(maybeWrapped.config)))
    ) {
      config = (maybeWrapped.config as Record<string, unknown> | null) ?? null;
      markVerified = maybeWrapped.markVerified === true;
    } else {
      config = maybeWrapped;
    }
  } else {
    return c.json({ error: "Body must be an object or null" }, 400);
  }
  try {
    await saveIntegrationConfig(provider, config, { markVerified });
    const statuses = await getAllIntegrationStatuses();
    return c.json(statuses[provider]);
  } catch (err) {
    console.error("[settings] failed to save integration:", err);
    return c.json({ error: "Internal server error" }, 500);
  }
});

settingsRoutes.post("/integrations/:provider/test", async (c) => {
  const provider = parseProvider(c.req.param("provider"));
  if (!provider) return c.json({ error: "Unknown provider" }, 400);
  let overrides: Record<string, unknown> | null = null;
  try {
    const body = await c.req.json();
    if (body && typeof body === "object" && !Array.isArray(body)) {
      overrides = body as Record<string, unknown>;
    }
  } catch {
    // Empty body is allowed — falls back to stored creds.
  }
  try {
    const result = await testIntegrationEphemeral(provider, overrides);
    return c.json(result);
  } catch (err) {
    console.error("[settings] test probe crashed:", err);
    const msg = err instanceof Error ? err.message : String(err);
    return c.json({ ok: false, error: msg }, 500);
  }
});
