import { spawn } from "node:child_process";
import { mkdir, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import os from "node:os";
import { eq } from "drizzle-orm";
import { db } from "../db/index.js";
import { skillFiles, skillVersions, skills } from "../db/schema.js";

const GIT_ROOT = path.join(os.tmpdir(), "context-studio-skill-repos");

// Cache of materialized repos keyed by versionId. Versions are immutable
// once published so we never need to rebuild.
const materialized = new Set<string>();

function run(
  cmd: string,
  args: string[],
  opts: { cwd?: string; input?: Buffer } = {}
): Promise<{ stdout: Buffer; stderr: Buffer; code: number }> {
  return new Promise((resolve, reject) => {
    const p = spawn(cmd, args, { cwd: opts.cwd });
    const out: Buffer[] = [];
    const err: Buffer[] = [];
    p.stdout.on("data", (c) => out.push(c));
    p.stderr.on("data", (c) => err.push(c));
    p.on("error", reject);
    p.on("close", (code) =>
      resolve({ stdout: Buffer.concat(out), stderr: Buffer.concat(err), code: code ?? -1 })
    );
    if (opts.input) {
      p.stdin.end(opts.input);
    } else {
      p.stdin.end();
    }
  });
}

export function repoPathForVersion(versionId: string): string {
  return path.join(GIT_ROOT, versionId);
}

// Materialize a published skill version into a git repo on disk, idempotently.
export async function materializeVersion(versionId: string): Promise<string> {
  const repoDir = repoPathForVersion(versionId);
  if (materialized.has(versionId)) return repoDir;

  const [version] = await db
    .select()
    .from(skillVersions)
    .where(eq(skillVersions.id, versionId));
  if (!version) throw new Error("version not found");
  const [skill] = await db.select().from(skills).where(eq(skills.id, version.skillId));
  if (!skill) throw new Error("skill not found");

  await rm(repoDir, { recursive: true, force: true });
  await mkdir(repoDir, { recursive: true });

  // Plugin root layout: .claude-plugin/plugin.json + skills/<slug>/*
  const pluginJson = {
    name: skill.name,
    version: version.version,
    description: skill.description,
  };
  await mkdir(path.join(repoDir, ".claude-plugin"), { recursive: true });
  await writeFile(
    path.join(repoDir, ".claude-plugin", "plugin.json"),
    JSON.stringify(pluginJson, null, 2)
  );

  const skillRoot = path.join(repoDir, "skills", skill.name);
  await mkdir(skillRoot, { recursive: true });

  const files = await db
    .select()
    .from(skillFiles)
    .where(eq(skillFiles.versionId, versionId));
  for (const f of files) {
    const dest = path.join(skillRoot, f.path);
    await mkdir(path.dirname(dest), { recursive: true });
    if (f.content !== null) {
      await writeFile(dest, f.content, "utf8");
    } else if (f.binaryContent) {
      await writeFile(dest, Buffer.from(f.binaryContent, "base64"));
    } else {
      await writeFile(dest, "");
    }
  }

  const env = {
    GIT_AUTHOR_NAME: "Context Studio",
    GIT_AUTHOR_EMAIL: "skills@context-studio.local",
    GIT_COMMITTER_NAME: "Context Studio",
    GIT_COMMITTER_EMAIL: "skills@context-studio.local",
  };

  const runInRepo = async (args: string[]) => {
    const r = await new Promise<{ code: number; stderr: Buffer }>((resolve, reject) => {
      const p = spawn("git", args, { cwd: repoDir, env: { ...process.env, ...env } });
      const err: Buffer[] = [];
      p.stderr.on("data", (c) => err.push(c));
      p.on("error", reject);
      p.on("close", (code) => resolve({ code: code ?? -1, stderr: Buffer.concat(err) }));
      p.stdin.end();
    });
    if (r.code !== 0) {
      throw new Error(`git ${args.join(" ")} failed: ${r.stderr.toString()}`);
    }
  };

  await runInRepo(["init", "-q", "-b", "main"]);
  await runInRepo(["add", "-A"]);
  await runInRepo(["commit", "-q", "-m", `Publish ${skill.name} ${version.version}`]);
  // Make pack serving fast
  await runInRepo(["update-server-info"]);

  materialized.add(versionId);
  return repoDir;
}

// Smart HTTP v2: handle GET /info/refs?service=git-upload-pack
export async function handleInfoRefs(repoDir: string): Promise<Buffer> {
  const { stdout, code, stderr } = await run(
    "git",
    ["upload-pack", "--stateless-rpc", "--advertise-refs", repoDir]
  );
  if (code !== 0) {
    throw new Error(`upload-pack advertise failed: ${stderr.toString()}`);
  }
  // Prefix with the service pkt-line header Git clients expect
  const header = pktLine("# service=git-upload-pack\n");
  const flush = Buffer.from("0000", "ascii");
  return Buffer.concat([header, flush, stdout]);
}

// Smart HTTP v2: handle POST /git-upload-pack
export async function handleUploadPack(
  repoDir: string,
  body: Buffer
): Promise<Buffer> {
  const { stdout, code, stderr } = await run(
    "git",
    ["upload-pack", "--stateless-rpc", repoDir],
    { input: body }
  );
  if (code !== 0) {
    throw new Error(`upload-pack failed: ${stderr.toString()}`);
  }
  return stdout;
}

function pktLine(data: string): Buffer {
  const len = data.length + 4;
  const header = len.toString(16).padStart(4, "0");
  return Buffer.from(header + data, "utf8");
}
