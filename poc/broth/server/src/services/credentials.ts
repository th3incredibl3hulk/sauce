import { eq } from "drizzle-orm";
import { db } from "../db/index.js";
import { integrationCredentials } from "../db/schema.js";
import {
  ConfluenceNotConfiguredError,
  ConfluenceApiError,
} from "./confluence.js";
import {
  CollibraNotConfiguredError,
  CollibraApiError,
  resetCollibraTokenCache,
} from "./collibra.js";

export type IntegrationProvider = "confluence" | "collibra" | "github";

export interface ConfluenceConfigShape {
  baseUrl: string;
  email: string;
  apiToken: string;
}

export interface CollibraConfigShape {
  baseUrl: string;
  oauthClientId?: string;
  oauthClientSecret?: string;
  username?: string;
  password?: string;
}

export interface GithubConfigShape {
  sshKey?: string;
  sshKeyPath?: string;
  knownHostsPath?: string;
}

type AnyConfig = Record<string, unknown>;

interface CacheEntry {
  config: AnyConfig | null;
  lastCheckedAt: Date | null;
  lastError: string | null;
}

const cache = new Map<IntegrationProvider, CacheEntry>();

async function loadRow(provider: IntegrationProvider): Promise<CacheEntry> {
  const cached = cache.get(provider);
  if (cached) return cached;
  const rows = await db
    .select()
    .from(integrationCredentials)
    .where(eq(integrationCredentials.provider, provider))
    .limit(1);
  const row = rows[0];
  const entry: CacheEntry = row
    ? {
        config: (row.config as AnyConfig) ?? null,
        lastCheckedAt: row.lastCheckedAt,
        lastError: row.lastError,
      }
    : { config: null, lastCheckedAt: null, lastError: null };
  cache.set(provider, entry);
  return entry;
}

export function bumpCredentialsVersion(provider: IntegrationProvider): void {
  cache.delete(provider);
  if (provider === "collibra") resetCollibraTokenCache();
}

function isNonEmptyString(v: unknown): v is string {
  return typeof v === "string" && v.trim().length > 0;
}

export async function getConfluenceConfig(): Promise<ConfluenceConfigShape> {
  const entry = await loadRow("confluence");
  const cfg = entry.config as Partial<ConfluenceConfigShape> | null;
  if (
    !cfg ||
    !isNonEmptyString(cfg.baseUrl) ||
    !isNonEmptyString(cfg.email) ||
    !isNonEmptyString(cfg.apiToken)
  ) {
    throw new ConfluenceNotConfiguredError(
      "Confluence is not configured. Configure it on the Settings page."
    );
  }
  return {
    baseUrl: cfg.baseUrl.replace(/\/$/, ""),
    email: cfg.email,
    apiToken: cfg.apiToken,
  };
}

export async function getCollibraConfig(): Promise<CollibraConfigShape> {
  const entry = await loadRow("collibra");
  const cfg = entry.config as Partial<CollibraConfigShape> | null;
  if (!cfg || !isNonEmptyString(cfg.baseUrl)) {
    throw new CollibraNotConfiguredError(
      "Collibra is not configured. Configure it on the Settings page."
    );
  }
  const hasOAuth =
    isNonEmptyString(cfg.oauthClientId) && isNonEmptyString(cfg.oauthClientSecret);
  const hasBasic = isNonEmptyString(cfg.username) && isNonEmptyString(cfg.password);
  if (!hasOAuth && !hasBasic) {
    throw new CollibraNotConfiguredError(
      "Collibra credentials are incomplete. Provide OAuth client id+secret or username+password."
    );
  }
  return {
    baseUrl: cfg.baseUrl.replace(/\/$/, ""),
    oauthClientId: cfg.oauthClientId,
    oauthClientSecret: cfg.oauthClientSecret,
    username: cfg.username,
    password: cfg.password,
  };
}

export async function getGithubConfig(): Promise<GithubConfigShape> {
  const entry = await loadRow("github");
  const cfg = entry.config as Partial<GithubConfigShape> | null;
  if (
    !cfg ||
    (!isNonEmptyString(cfg.sshKey) && !isNonEmptyString(cfg.sshKeyPath))
  ) {
    throw new GithubNotConfiguredError(
      "GitHub is not configured. Configure it on the Settings page."
    );
  }
  return cfg as GithubConfigShape;
}

export class GithubNotConfiguredError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "GithubNotConfiguredError";
  }
}

export interface IntegrationStatus {
  configured: boolean;
  connected: boolean;
  lastCheckedAt: string | null;
  lastError: string | null;
  fields: AnyConfig;
}

function maskConfluence(cfg: AnyConfig | null): AnyConfig {
  if (!cfg) return { baseUrl: "", email: "", hasApiToken: false };
  return {
    baseUrl: typeof cfg.baseUrl === "string" ? cfg.baseUrl : "",
    email: typeof cfg.email === "string" ? cfg.email : "",
    hasApiToken: isNonEmptyString(cfg.apiToken),
  };
}

function maskCollibra(cfg: AnyConfig | null): AnyConfig {
  if (!cfg)
    return {
      baseUrl: "",
      oauthClientId: "",
      hasOauthClientSecret: false,
      username: "",
      hasPassword: false,
    };
  return {
    baseUrl: typeof cfg.baseUrl === "string" ? cfg.baseUrl : "",
    oauthClientId:
      typeof cfg.oauthClientId === "string" ? cfg.oauthClientId : "",
    hasOauthClientSecret: isNonEmptyString(cfg.oauthClientSecret),
    username: typeof cfg.username === "string" ? cfg.username : "",
    hasPassword: isNonEmptyString(cfg.password),
  };
}

function maskGithub(cfg: AnyConfig | null): AnyConfig {
  if (!cfg) return { sshKeyPath: "", hasSshKey: false, knownHostsPath: "" };
  return {
    sshKeyPath: typeof cfg.sshKeyPath === "string" ? cfg.sshKeyPath : "",
    hasSshKey: isNonEmptyString(cfg.sshKey),
    knownHostsPath:
      typeof cfg.knownHostsPath === "string" ? cfg.knownHostsPath : "",
  };
}

function maskFields(provider: IntegrationProvider, cfg: AnyConfig | null): AnyConfig {
  if (provider === "confluence") return maskConfluence(cfg);
  if (provider === "collibra") return maskCollibra(cfg);
  return maskGithub(cfg);
}

function isConfigured(provider: IntegrationProvider, cfg: AnyConfig | null): boolean {
  if (!cfg) return false;
  if (provider === "confluence") {
    return (
      isNonEmptyString(cfg.baseUrl) &&
      isNonEmptyString(cfg.email) &&
      isNonEmptyString(cfg.apiToken)
    );
  }
  if (provider === "collibra") {
    if (!isNonEmptyString(cfg.baseUrl)) return false;
    const hasOAuth =
      isNonEmptyString(cfg.oauthClientId) &&
      isNonEmptyString(cfg.oauthClientSecret);
    const hasBasic =
      isNonEmptyString(cfg.username) && isNonEmptyString(cfg.password);
    return hasOAuth || hasBasic;
  }
  return isNonEmptyString(cfg.sshKey) || isNonEmptyString(cfg.sshKeyPath);
}

export async function getAllIntegrationStatuses(): Promise<
  Record<IntegrationProvider, IntegrationStatus>
> {
  const rows = await db.select().from(integrationCredentials);
  const byProvider = new Map(rows.map((r) => [r.provider as IntegrationProvider, r]));
  const providers: IntegrationProvider[] = ["confluence", "collibra", "github"];
  const out = {} as Record<IntegrationProvider, IntegrationStatus>;
  for (const p of providers) {
    const row = byProvider.get(p);
    const cfg = (row?.config as AnyConfig | undefined) ?? null;
    const configured = isConfigured(p, cfg);
    const lastCheckedAt = row?.lastCheckedAt ?? null;
    const lastError = row?.lastError ?? null;
    out[p] = {
      configured,
      connected: configured && !!lastCheckedAt && !lastError,
      lastCheckedAt: lastCheckedAt ? lastCheckedAt.toISOString() : null,
      lastError,
      fields: maskFields(p, cfg),
    };
  }
  return out;
}

async function loadExistingConfig(
  provider: IntegrationProvider
): Promise<AnyConfig> {
  const existingRow = await db
    .select()
    .from(integrationCredentials)
    .where(eq(integrationCredentials.provider, provider))
    .limit(1);
  return (existingRow[0]?.config as AnyConfig | undefined) ?? {};
}

function mergeRawConfig(existing: AnyConfig, rawConfig: AnyConfig): AnyConfig {
  const merged: AnyConfig = { ...existing };
  for (const [k, v] of Object.entries(rawConfig)) {
    if (v === undefined) continue;
    if (typeof v === "string") {
      const trimmed = v.trim();
      if (trimmed.length === 0) delete merged[k];
      else merged[k] = trimmed;
    } else if (v === null) {
      delete merged[k];
    } else {
      merged[k] = v;
    }
  }
  return merged;
}

export async function saveIntegrationConfig(
  provider: IntegrationProvider,
  rawConfig: AnyConfig | null,
  opts: { markVerified?: boolean } = {}
): Promise<void> {
  // Merge semantics: undefined keys preserve existing, "" clears a field,
  // explicit null as the whole body deletes the row.
  if (rawConfig === null) {
    await db
      .delete(integrationCredentials)
      .where(eq(integrationCredentials.provider, provider));
    bumpCredentialsVersion(provider);
    return;
  }
  const existing = await loadExistingConfig(provider);
  const merged = mergeRawConfig(existing, rawConfig);
  if (Object.keys(merged).length === 0) {
    await db
      .delete(integrationCredentials)
      .where(eq(integrationCredentials.provider, provider));
    bumpCredentialsVersion(provider);
    return;
  }
  const lastCheckedAt = opts.markVerified ? new Date() : null;
  const lastError = null;
  await db
    .insert(integrationCredentials)
    .values({
      provider,
      config: merged,
      lastCheckedAt,
      lastError,
      updatedAt: new Date(),
    })
    .onConflictDoUpdate({
      target: integrationCredentials.provider,
      set: {
        config: merged,
        lastCheckedAt,
        lastError,
        updatedAt: new Date(),
      },
    });
  bumpCredentialsVersion(provider);
}

export interface TestResult {
  ok: boolean;
  error?: string;
}

function coerceConfluenceConfig(cfg: AnyConfig): ConfluenceConfigShape {
  if (
    !isNonEmptyString(cfg.baseUrl) ||
    !isNonEmptyString(cfg.email) ||
    !isNonEmptyString(cfg.apiToken)
  ) {
    throw new ConfluenceNotConfiguredError(
      "Confluence credentials are incomplete."
    );
  }
  return {
    baseUrl: cfg.baseUrl.replace(/\/$/, ""),
    email: cfg.email,
    apiToken: cfg.apiToken,
  };
}

function coerceCollibraConfig(cfg: AnyConfig): CollibraConfigShape {
  if (!isNonEmptyString(cfg.baseUrl)) {
    throw new CollibraNotConfiguredError("Collibra base URL is required.");
  }
  const hasOAuth =
    isNonEmptyString(cfg.oauthClientId) &&
    isNonEmptyString(cfg.oauthClientSecret);
  const hasBasic =
    isNonEmptyString(cfg.username) && isNonEmptyString(cfg.password);
  if (!hasOAuth && !hasBasic) {
    throw new CollibraNotConfiguredError(
      "Collibra credentials are incomplete."
    );
  }
  return {
    baseUrl: cfg.baseUrl.replace(/\/$/, ""),
    oauthClientId: cfg.oauthClientId as string | undefined,
    oauthClientSecret: cfg.oauthClientSecret as string | undefined,
    username: cfg.username as string | undefined,
    password: cfg.password as string | undefined,
  };
}

function coerceGithubConfig(cfg: AnyConfig): GithubConfigShape {
  if (!isNonEmptyString(cfg.sshKey) && !isNonEmptyString(cfg.sshKeyPath)) {
    throw new GithubNotConfiguredError("No SSH key or key path provided.");
  }
  return cfg as GithubConfigShape;
}

async function probeConfluence(cfg: ConfluenceConfigShape): Promise<void> {
  const encoded = Buffer.from(`${cfg.email}:${cfg.apiToken}`).toString("base64");
  const res = await fetch(`${cfg.baseUrl}/rest/api/space?limit=1`, {
    headers: { Authorization: `Basic ${encoded}`, Accept: "application/json" },
  });
  if (!res.ok) {
    const text = await res.text();
    throw new ConfluenceApiError(
      `HTTP ${res.status} ${text.slice(0, 200)}`,
      res.status
    );
  }
}

async function probeCollibra(cfg: CollibraConfigShape): Promise<void> {
  if (cfg.oauthClientId && cfg.oauthClientSecret) {
    const body = new URLSearchParams({
      grant_type: "client_credentials",
      client_id: cfg.oauthClientId,
      client_secret: cfg.oauthClientSecret,
    });
    const res = await fetch(`${cfg.baseUrl}/rest/oauth/v2/token`, {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: body.toString(),
    });
    if (!res.ok) {
      const text = await res.text();
      throw new CollibraApiError(
        `OAuth token request failed: HTTP ${res.status} ${text.slice(0, 200)}`,
        res.status
      );
    }
    return;
  }
  const encoded = Buffer.from(`${cfg.username}:${cfg.password}`).toString("base64");
  const res = await fetch(`${cfg.baseUrl}/rest/2.0/auth/sessions/current`, {
    headers: { Authorization: `Basic ${encoded}`, Accept: "application/json" },
  });
  if (!res.ok) {
    const text = await res.text();
    throw new CollibraApiError(
      `HTTP ${res.status} ${text.slice(0, 200)}`,
      res.status
    );
  }
}

async function probeGithub(cfg: GithubConfigShape): Promise<void> {
  const key = cfg.sshKey ?? null;
  if (key) {
    if (!/BEGIN (OPENSSH|RSA|EC|DSA) PRIVATE KEY/.test(key)) {
      throw new Error("SSH key does not look like an OpenSSH/PEM private key");
    }
    return;
  }
  if (cfg.sshKeyPath) {
    const { readFile } = await import("node:fs/promises");
    const content = await readFile(cfg.sshKeyPath, "utf8");
    if (!/BEGIN (OPENSSH|RSA|EC|DSA) PRIVATE KEY/.test(content)) {
      throw new Error("SSH key file does not look like an OpenSSH/PEM private key");
    }
    return;
  }
  throw new GithubNotConfiguredError("No SSH key or key path set");
}

// Ephemeral test: merges the caller's overrides onto the currently stored
// values (so user can edit only the base URL without re-entering secrets),
// probes the merged config, and does NOT persist anything to the DB.
export async function testIntegrationEphemeral(
  provider: IntegrationProvider,
  overrides: AnyConfig | null
): Promise<TestResult> {
  try {
    const existing = await loadExistingConfig(provider);
    const merged = overrides ? mergeRawConfig(existing, overrides) : existing;
    if (provider === "confluence") await probeConfluence(coerceConfluenceConfig(merged));
    else if (provider === "collibra") await probeCollibra(coerceCollibraConfig(merged));
    else await probeGithub(coerceGithubConfig(merged));
    return { ok: true };
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    return { ok: false, error: msg };
  }
}
