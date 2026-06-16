# Demo TODO

Running list of things to add to the demo. Add to this list as items come up; remove items once shipped.

## Items

1. ~~**Remove everything about triples**~~ ✅ shipped
   - Plan:
     - **Server — delete:**
       - `server/src/routes/triples.ts` (whole file)
       - `server/src/queue/triples-worker.ts` (whole file)
       - `server/src/services/triples-extractor.ts` (whole file)
     - **Server — edit:**
       - `server/src/db/schema.ts`: drop `projectTriples` (L219–266), `tripleStatusEnum` / `tripleOriginEnum` (L222–227), `tripleExtractionRuns` (L268–296). Add a migration to drop the tables + enums.
       - `server/src/index.ts` L8–20: remove `handleTriplesJob` / `recoverStaleTripleRuns` imports and queue registration.
       - `server/src/app.ts`: unmount the triples router.
       - `server/src/mcp/server.ts`: remove `list_triples` tool def (L106–120), its dispatch case (L181–207), and its entry in the default `enabledTools` JSON (L159).
     - **Client — delete:**
       - `client/src/components/ProjectTriplesPanel.tsx`
     - **Client — edit:**
       - `client/src/routes/projects_.$projectId.tsx` L212, L230: remove the `__TRIPLES_FF__`-gated tab/section and the panel import.
       - `client/src/components/ProjectMcpPanel.tsx` L13–15: drop the `list_triples` filter.
       - `client/src/components/ProjectWarningsPanel.tsx`: strip all `__TRIPLES_FF__` branches (L28, L106, L122, L239, L248) — collapse to the non-triples path.
       - `client/src/lib/types.ts` L271–322: remove `TripleStatus`, `TripleOrigin`, `ProjectTriple`, `TripleRunStatus`, `TripleExtractionRun`.
       - `client/vite.config.ts` L12–14: remove the `__TRIPLES_FF__` define.
     - **Cleanup:** grep `-i triple` client+server, remove `TRIPLES_FORCE_REGENERATE` from any `.env`/docs, drop related react-query keys, delete unused worker queue name.
     - **Verify:** typecheck both packages, run the server, confirm MCP `tools/list` no longer lists `list_triples`, confirm project page has no triples tab.

2. ~~**Hide "warnings" behind a feature flag**~~ ✅ shipped
   - Plan:
     - **Add the flag:** `client/vite.config.ts` L12–14 — add `__WARNINGS_FF__: JSON.stringify(process.env.WARNINGS_FF === "true")` alongside the existing flags. Add the matching TS global type where `__SKILLS_FF__` / `__TRIPLES_FF__` are declared.
     - **Client gating:**
       - `client/src/routes/projects_.$projectId.tsx`: wrap the Warnings `TabsTrigger` + `TabsContent` in `{__WARNINGS_FF__ && ...}` (same pattern as `__TRIPLES_FF__`).
       - `client/src/components/ProjectWarningsPanel.tsx`, `client/src/components/warnings-ui.tsx`: keep the code, but ensure nothing imports them unconditionally outside the gated route branch. If `WarningCountBadge` is rendered elsewhere (e.g., project cards), gate those call sites too.
     - **Server gating (optional, lighter):** either
       - (a) leave `server/src/routes/warnings.ts` mounted (dead endpoints are harmless since no UI calls them), **or**
       - (b) gate the router mount in `server/src/app.ts` behind `process.env.WARNINGS_FF === "true"` for symmetry. Recommend (b) so the MCP/API surface matches the UI.
     - **Default:** `WARNINGS_FF` unset → warnings hidden. Document the flag in the README / `.env.example`.
     - **Verify:** run with and without `WARNINGS_FF=true`; confirm tab hides and any badges disappear with it off.

3. ~~**Improve MCP description to ease tools detection**~~ ✅ shipped
   - Plan:
     - **Goal:** make each tool's description front-load the _intent keywords_ a calling model searches for ("look up", "find", "what does the project know about…"), name the input shape, and state when NOT to use it — so the client picks the right tool on the first try.
     - **Edit `server/src/mcp/server.ts`:**
       - `SERVER_INFO` (L20–21): change `name` to something semantic like `"ontotest-project-knowledge"` and add a `title` + richer server description via MCP server capabilities (the SDK supports an `instructions` field on the server — use it to describe the overall purpose: "Knowledge, ontology, and facts for a single ontotest project. Use these tools to answer questions about the project's documents, linked ontology, and curated facts.").
       - `search_context` (L44–59): lead with the use case. Draft: _"Answer questions about this project using its knowledge base. Full-text (BM25) search over the project's linked files, folders, and local markdown, plus its curated plain-English facts. Use this as the default retrieval tool when the user asks anything about the project's content. Returns ranked document chunks and fact hits."_
       - `search_ontology` (L61–72): _"Search the project's linked ontology (TTL). Use when the user asks about classes, properties, or relationships defined in the ontology (e.g. 'what classes exist', 'is there a property for X'). Returns matching TTL snippets. Empty if no ontology is linked — fall back to `search_context`."_
       - `search_facts` (L74–88): _"Search only the project's curated facts (one-sentence assertions). Use when the user asks 'what do we know / what's asserted about X' and wants the canonical statements, not source documents. Filter by status=ready (approved) or suggested (pending review)."_
       - `suggest_fact` (L90–104): _"Propose a new fact (single plain-English sentence) about this project. Stored as status=suggested for admin review. Use when the user explicitly wants to record or propose a new assertion — not for answering questions."_
       - `list_triples` (L106–120): **removed** under item 1.
     - **Consistency pass:** every description ends with a one-liner "Use when…" and a "Do NOT use for…" where it disambiguates from a sibling tool. Keep each under ~400 chars to stay friendly to tool-picker context windows.
     - **Verify:** call `tools/list` from an MCP client (Claude Desktop or `mcp` CLI) and sanity-check that descriptions read cleanly; run a few sample prompts and confirm the right tool is selected.

4. ~~**Project-level MCP description (editable + AI-suggest)**~~ ✅ shipped
   - Context: _not_ about the existing `projects.description` column (already ships end-to-end). This is about the MCP server-level "instructions" string that item #3 introduces — making it per-project, user-editable, with an AI-suggest draft. Ship after (or bundled with) item #3.
   - Plan:
     - **Schema — `server/src/db/schema.ts` (projects, L151–163):** add nullable column `mcpInstructions: text("mcp_instructions")`. Generate a drizzle migration.
     - **Server — `server/src/routes/projects.ts`:**
       - PATCH `/api/projects/:id` (L128–155): accept `mcpInstructions` in the body.
       - List / get-one projections: include `mcpInstructions`.
       - New `POST /api/projects/:id/mcp-instructions/suggest`: calls the LLM with the project's `name` + `description` + list of enabled tools, returns a candidate instructions string. Does NOT auto-save — client decides.
     - **MCP wiring — `server/src/mcp/server.ts`:** where item #3 sets the server's `instructions`, prefer `project.mcpInstructions` when non-empty; otherwise fall back to the generic default from item #3.
     - **Types — `client/src/lib/types.ts` (`Project`, L206–215):** add `mcpInstructions: string | null`.
     - **Client UI — `client/src/routes/projects_.$projectId.tsx`:**
       - New "MCP Instructions" section near the existing MCP panel.
       - Multiline textarea bound to `mcpInstructions`, Save button (PATCH), and a "Suggest with AI" button that fills the textarea with the suggest endpoint's response as an editable draft.
       - Read-only preview of the _effective_ string (override or fallback) so the user sees what the MCP client will actually receive.
     - **Verify:** edit → save → reconnect MCP client and confirm `instructions` reflects the edit; "Suggest with AI" populates the textarea with a sensible draft.

5. ~~**Admin MCP tool: `push_files` (bulk file upload)**~~ ✅ shipped
   - Context: demo-only. No server-side auth — admin tools are _flagged_ as admin and gated behind a feature flag. Note as insecure in docs.
   - Plan:
     - **Feature flag:**
       - `client/vite.config.ts`: add `__ADMIN_MCP_FF__: JSON.stringify(process.env.ADMIN_MCP_FF === "true")` (same pattern as existing flags).
       - Server: read `process.env.ADMIN_MCP_FF === "true"` in `server/src/mcp/server.ts` when building `TOOL_DEFS`; include admin tools only when on.
     - **Shared service:** extract the document-creation + `projectKbItems` linking block from `server/src/routes/projects.ts` L182–235 into a helper (e.g. `server/src/services/kb-upload.ts`). Both the REST route and the new MCP tool call the service.
     - **Tool — `server/src/mcp/server.ts`:**
       - Add `push_files` to `TOOL_DEFS`. Input schema: `{ files: Array<{ path: string; content: string; mime?: string }> }`. UTF-8 text only for the demo; binary out of scope.
       - Description front-loads intent and admin-ness, e.g.: _"[ADMIN] Bulk-upload files into this project's knowledge base. Accepts one or more `{ path, content }` entries (UTF-8 text). Each file becomes a KB document linked to the project. Use this to seed or refresh a project's documents programmatically. Do NOT use for retrieval — use `search_context` instead."_
       - Mark admin tools in metadata: internal `admin: true` marker + `annotations.audience: ["admin"]` if the SDK supports it.
       - `dispatchTool`: route `push_files` to `handlePushFiles(projectId, args)` calling the shared service. Return `{ uploaded: [{ id, path }], skipped: [...] }`.
       - Include `push_files` in the default `enabledTools` JSON **only when `ADMIN_MCP_FF` is on**.
     - **Client — `client/src/components/ProjectMcpPanel.tsx`:** when `__ADMIN_MCP_FF__` is false, filter admin tools out (same pattern that hid `list_triples`); when true, show an "Admin" badge next to admin tools.
     - **Logging:** `mcpCallLogs` already captures all MCP calls — just verify admin calls land there.
     - **Verify:** with `ADMIN_MCP_FF=true`, `tools/list` includes `push_files`; calling it with 2–3 small markdown entries creates new docs visible on the KB tab and findable via `search_context`. With the flag off, `push_files` is absent.

6. ~~**Collibra integration in projects (KB import)**~~ ✅ shipped
   - Context: mirror the Confluence KB-import pattern (credentials from `server/.env` + picker dialog → `POST /projects/:id/kb/...`). The Collibra _service_ already exists (`server/src/services/collibra.ts`: `listGlossaries`, `listGlossaryAssets`, `getAssetDetails`, `assetToMarkdown`, `stripHtml`, `getCollibraBaseUrl`) and is used today by the ontology flow (`server/src/queue/collibra-import-worker.ts` + `CollibraSourcePicker.tsx` inside `CreateOntologyDialog`). Reuse all of it. HTML inside string attributes is already stripped by `assetToMarkdown` via `stripHtml` — verify once and do not re-invent.
   - Plan:
     - **Schema — `server/src/db/schema.ts`:** extend the KB origin enum (L30–35) with `"collibra_glossary"` and `"collibra_data_product"`. Generate a drizzle migration. Update `KbUploadOrigin` type in `server/src/services/kb-upload.ts`.
     - **Service — `server/src/services/collibra.ts`:** add Data Product listing/details. Data Products are a Collibra asset _type_, not a domain type. Add:
       - `listDataProductDomains()` — same shape as `listGlossaries()` but filter on domain type name `"Data Product Catalog"` (or equivalent — confirm exact name on the tenant during implementation; if a single global community is used instead, expose `listDataProducts()` directly).
       - `listDataProductAssets(domainId, {cursor, limit})` — identical to `listGlossaryAssets` but constrained by asset type `"Data Product"`; reuse `gql()` helper and pagination.
       - No new MD renderer — `assetToMarkdown` already handles any asset type generically.
     - **Server routes — `server/src/routes/collibra.ts`:** add `GET /collibra/data-products` and `GET /collibra/data-products/:domainId/assets` mirroring the glossary routes. Same `handleError` flow.
     - **KB import endpoint — `server/src/routes/projects.ts`:** add `POST /:id/kb/collibra` accepting
       ```
       { source: "glossary" | "data_product",
         selections: { domainId: string; domainName: string; assetIds?: string[] }[] }
       ```
       Behavior: if `assetIds` omitted → page through `listGlossaryAssets` / `listDataProductAssets` and import every asset in the domain; else import just those. For each asset: reuse the existing dedup-by-`(sourceId, sourceDocumentId)` pattern (same as Confluence L338–382), call `getAssetDetails` + `assetToMarkdown`, then link into `projectKbItems` with `origin: "collibra_glossary" | "collibra_data_product"`, `folderPath = <domainName>`, and `metadata: { source: "collibra", kind, domainId, domainName, assetId, assetType, assetUrl }`. Extract the "make-or-fetch document + link to project" block into a small helper in `server/src/services/kb-upload.ts` (`linkCollibraAsset` or similar) so both paths share it.
     - **Do NOT reuse `collibra-import-worker`:** that worker is scoped to ontology and writes `ontologyDocuments` / `ontologyCollibraSources`. KB import is a separate, synchronous request-response flow (like Confluence today). Background queueing can be added later if needed.
     - **Client types — `client/src/lib/types.ts`:** add `CollibraDataProductDomain`, matching `CollibraGlossary`. Extend `KbItemOrigin` with the two new values.
     - **Client queries — `client/src/lib/queries.ts`:** add `useCollibraDataProducts()` and `useCollibraDataProductAssets(domainId)` mirroring the glossary hooks (L228–293). Add `useImportCollibraToKb(projectId)` mutation.
     - **Client UI:**
       - Split `CollibraSourcePicker.tsx` into a generic `<CollibraDomainPicker kind="glossary" | "data_product" />` so both tabs can share it, or add a sibling picker — pick whichever needs less churn in `CreateOntologyDialog`. Do not regress the ontology flow.
       - New `client/src/components/CollibraImportDialog.tsx` — same shape as `ConfluenceImportDialog.tsx` (L1–264): "not configured" empty state reading the existing `code: "not_configured"` error, tabbed UI (Glossary / Data Product), per-domain checkbox with optional "expand to pick specific assets" (lazy-loaded via the assets endpoint), selected-items pane, Import button.
       - Wire from `client/src/components/ProjectKbPanel.tsx` (next to the Confluence import button around L37). Use the same dropdown pattern for "Add source".
     - **Docs / `.env.example`:** already documents `COLLIBRA_*` vars — confirm the README lists the Data Product requirement and notes that HTML in string attributes is stripped on import.
     - **Verify:** with `COLLIBRA_*` env vars set, (a) import one glossary (asset-level subset + whole-domain), (b) import one data-product domain, confirm docs appear on the KB tab, `folderPath` = domain name, `search_context` finds them, and re-import is a no-op thanks to the `(projectId, documentId)` dedup. With env unset, the dialog shows the "not configured" hint.

7. **Add GitHub source with "folder specification"**
   - Context: user pastes a GitHub URL; backend clones the repo (always `main`, shallow), returns the file tree; user picks folders/files; backend reads only the picked paths and sends them through `uploadKbFiles`. SSH key lives in `server/.env`. Must be memory-safe — do NOT read the whole repo into memory or send the tree as file contents. **Binary safety:** only import text files (extension allowlist).
   - Plan:
     - **Dependencies:** add `simple-git` to `server/package.json` (via pnpm). Avoids shelling out raw `git` and handles env injection for `GIT_SSH_COMMAND` cleanly.
     - **Env / credentials — `server/.env.example`:** document
       ```
       GITHUB_SSH_KEY_PATH=/absolute/path/to/id_ed25519   # preferred
       # or
       GITHUB_SSH_KEY="-----BEGIN OPENSSH PRIVATE KEY-----\n..."  # inline, newlines escaped
       GITHUB_SSH_KNOWN_HOSTS_PATH=                              # optional; falls back to ~/.ssh/known_hosts
       ```
       If only `GITHUB_SSH_KEY` is set (inline), write it to a 0600 tmp file on first use and cache the path for the process lifetime. Never log the key.
     - **Schema — `server/src/db/schema.ts`:** add `"github_file"` and `"github_folder"` to the KB origin enum; generate migration. Update `KbUploadOrigin` in `kb-upload.ts`.
     - **Service — new `server/src/services/github.ts`:**
       - `parseGithubUrl(input: string): { owner: string; repo: string; sshUrl: string; httpsUrl: string }` — accept `git@github.com:owner/repo(.git)?`, `https://github.com/owner/repo(.git)?(/tree/...)?`. Reject anything else. Never trust user input beyond the normalized shape.
       - `withRepoClone<T>(sshUrl, fn: (repoDir) => Promise<T>): Promise<T>` — clones to `fs.mkdtempSync(path.join(os.tmpdir(), "ontotest-gh-"))` with `simple-git` options `--depth 1 --single-branch --branch main --filter=blob:none` (partial clone; blobs fetched on demand). Sets `GIT_SSH_COMMAND = "ssh -i <keyPath> -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"`. Always `rm -rf` the tmp dir in a `finally`.
       - `listRepoTree(sshUrl): Promise<{ path: string; type: "blob" | "tree"; size: number }[]>` — runs inside `withRepoClone`, uses `git ls-tree -r -l HEAD` (name + size). Filter out paths larger than `MAX_FILE_BYTES` (e.g. 512 KB) and non-text extensions up front so the client never sees them. Return only the slim array — never the file contents.
       - `fetchRepoFiles(sshUrl, paths: string[]): AsyncIterable<{ path: string; content: string; size: number }>` — clones (or reuses if `cacheKey` is still valid within this request), then for each selected path: if it's a directory, walk it with `fs.readdir({ recursive: true })` and enumerate text files; read each file via a stream, reject if over `MAX_FILE_BYTES`, decode as UTF-8 (skip on replacement-char density > 10% → likely binary). Yield one at a time; never hold all files in memory simultaneously. Hard cap: `MAX_FILES_PER_IMPORT` (e.g. 500).
       - Constants at the top: `MAX_FILE_BYTES`, `MAX_FILES_PER_IMPORT`, `ALLOWED_EXTS` (`.md`, `.txt`, `.mdx`, `.rst`, `.csv`, `.json`, `.yaml`, `.yml`, `.py`, `.ts`, `.tsx`, `.js`, `.jsx`, `.go`, `.java`, `.rb`, `.rs`, `.sh`, `.sql` — start narrow, grow on demand).
       - Errors: `GithubNotConfiguredError`, `GithubUrlError`, `GithubCloneError` — mirror the Confluence error hierarchy so the client can show specific hints.
     - **Server routes — new `server/src/routes/github.ts`:**
       - `POST /github/tree` — body `{ url }`, returns `{ owner, repo, entries: TreeEntry[] }`. Fire-and-cleanup: one clone per request (no caching across requests — simpler and prevents stale state).
       - Mount in `server/src/app.ts`.
     - **KB import endpoint — `server/src/routes/projects.ts`:** `POST /:id/kb/github` accepting
       ```
       { url: string; paths: string[] }   // paths are blob or tree paths from the tree endpoint
       ```
       Pipeline: parse URL → `withRepoClone` → `fetchRepoFiles(url, paths)` → for each yielded file, call a streaming variant of `uploadKbFiles` (or just call `uploadKbFiles` once per batch of N files to bound memory). Set `origin: "github_file"` (single file) or `"github_folder"` (when the user selected a tree; `folderPath` = the selected tree path). `metadata: { source: "github", owner, repo, ref: "main", commitSha, path, url }`. Dedup via `(sourceId="github", sourceDocumentId=\`${owner}/${repo}@${commitSha}:${path}\`)`so re-importing the same commit is a no-op but a new commit brings in fresh docs (needed for #8 "resync"). Response:`{ uploaded: [...], skipped: [...] }`.
     - **Client types — `client/src/lib/types.ts`:** add `GithubTreeEntry`, extend `KbItemOrigin`.
     - **Client queries — `client/src/lib/queries.ts`:** `useGithubTree()` (mutation — takes a URL, returns the tree; not cached because it's slow and stateful). `useImportGithubToKb(projectId)` mutation.
     - **Client UI — new `client/src/components/GithubImportDialog.tsx`:**
       - URL input + "Load tree" button (disabled while pending).
       - On success: render a virtualized checkbox tree (`entries` are flat paths — build tree client-side). Each node shows size for blobs. Folder checkbox selects all text files within. Show running totals ("N files, ~M KB") so the user doesn't accidentally select 10k files.
       - "Import" button → `POST /:id/kb/github` with the selected paths. Display per-file progress if easy; otherwise a spinner + final count.
       - "Not configured" empty state when the tree endpoint returns `code: "not_configured"`, with instructions pointing at the env vars.
     - **Wire entry point — `client/src/components/ProjectKbPanel.tsx`:** add "Import from GitHub" next to the Confluence/Collibra entries in the dropdown.
     - **Docs / README:** add a "GitHub SSH key" section; warn that the key grants clone access to anything the user can see — single-tenant demo only, no per-user auth.
     - **Verify:** (a) paste a small public repo over SSH, load tree, import a single `.md` file → appears in KB. (b) pick a folder → N text files imported, binaries and oversized files skipped with a visible reason. (c) re-import same URL → dedup (zero new docs). (d) observe tmp dirs cleaned up after each request (`ls $TMPDIR/ontotest-gh-*` is empty). (e) with no SSH env vars set → dialog shows the "not configured" hint.
     - **Out of scope (for now):** private-repo HTTPS tokens, non-`main` branches, sparse checkout UI, re-sync (covered by item #8), webhooks.

8. **Settings page with per-integration credentials** _(was #10 — reordered first; credentials move fully to DB, env support dropped)_
   - Context: today every integration reads `process.env.*` at module load (`server/src/services/confluence.ts` L37–39, `server/src/services/collibra.ts` L26–33, future GitHub from #7). No UI surface exists for settings — the project page has General/KB/Ontology/Facts/Warnings/MCP/History/Search tabs (`client/src/routes/projects_.$projectId.tsx` L290–332) but nothing global. Credentials are global (single-tenant demo), not per-project. **Because we're doing this first, the DB becomes the only source of truth — env vars go away entirely.**
   - Plan:
     - **Schema — `server/src/db/schema.ts`:** new table `integrationCredentials` keyed by `provider: "confluence" | "collibra" | "github"` (pg enum `integrationProviderEnum`). Columns: `provider` (PK), `config jsonb` (Confluence `{baseUrl, email, apiToken}`; Collibra `{baseUrl, auth: {kind: "oauth"|"basic", ...}}`; GitHub `{sshKey, knownHostsPath?}`), `updatedAt`. Secrets stored in plaintext for the demo — add a `// DEMO ONLY` comment and a note in the README. Generate a drizzle migration.
     - **Credential resolver — new `server/src/services/credentials.ts`:** `getConfluenceConfig()`, `getCollibraConfig()`, `getGithubConfig()` each read the DB row; if missing/invalid, throw `NotConfiguredError` matching each service's existing `code: "not_configured"` error shape. Cache in-memory with a `bumpCredentialsVersion(provider)` invalidation hook called on write. **Rip out env-var reads** from `confluence.ts` `readConfig()` and `collibra.ts` `readConfig()` — those functions now just delegate. Delete `CONFLUENCE_*` and `COLLIBRA_*` from `server/.env.example` and the README (leave `DATABASE_URL` / `PORT` / future `GITHUB_*` per #7 plan — revisit if #7 also migrates to DB).
     - **Connected status — `server/src/services/credentials.ts`:** `getIntegrationStatus(provider): Promise<{connected: boolean, lastCheckedAt: Date | null, lastError: string | null}>`. "Connected" means the last probe succeeded; stored on the row as `lastCheckedAt` / `lastError` columns (add to schema). A successful save does NOT auto-mark connected — the Test button does.
     - **Server routes — new `server/src/routes/settings.ts`:**
       - `GET /settings/integrations` — returns `{ confluence: {configured, connected, lastCheckedAt, fields: {...with secrets masked as "••••" + presence booleans like hasApiToken: true}}, collibra: {...}, github: {...} }`. Never returns raw secrets.
       - `PUT /settings/integrations/:provider` — body is the provider's `config` shape. Clears `lastCheckedAt` / `lastError` (a config change invalidates any prior probe). Calls `bumpCredentialsVersion`. Body with all fields null/empty deletes the row → `configured: false`.
       - `POST /settings/integrations/:provider/test` — runs a cheap probe (Confluence: `/wiki/rest/api/space?limit=1`; Collibra: OAuth token fetch or `/rest/2.0/auth/sessions/current`; GitHub: `ls-remote` against a known repo or validate the key parses). Persists `lastCheckedAt` + `lastError` on the row. Returns `{ ok: true }` or `{ ok: false, error }`.
       - Mount in `server/src/app.ts`.
     - **Client types — `client/src/lib/types.ts`:** `IntegrationProvider`, `IntegrationCredentialStatus` (masked view with `configured`/`connected`/`lastCheckedAt`), per-provider config shapes.
     - **Client queries — `client/src/lib/queries.ts`:** `useIntegrationCredentials()`, `useSaveIntegrationCredentials(provider)`, `useTestIntegrationCredentials(provider)` — all invalidate the integrations query.
     - **Client UI:**
       - New route `client/src/routes/settings.tsx` — global `/settings` page. Top-level link in the app shell (same place project list is reached from).
       - Three cards (Confluence / Collibra / GitHub), each with its provider-specific form and masked current values with "Edit" reveal. Header shows one of three states: **Not configured** (no row), **Not connected** (row exists, no successful probe or `lastError` set), **Connected** (successful probe, with `lastCheckedAt` relative time). Save + "Test connection" buttons; Test updates the state in place.
     - **Verify:** (a) fresh DB → all three cards say "Not configured" and import dialogs show their existing `code: "not_configured"` empty state; (b) save valid Confluence creds → state = "Not connected"; (c) Test → "Connected" with timestamp; (d) Test with bad token → "Not connected" + error surface; (e) edit any field → reverts to "Not connected" until retested; (f) existing Confluence/Collibra import flows work unchanged once connected; (g) env vars for Confluence/Collibra are no longer read anywhere — grep `process.env.CONFLUENCE_` / `process.env.COLLIBRA_` in `server/src` returns zero hits.

9. ~~**Integration sources as first-class records + async imports**~~ ✅ shipped _(was #9, absorbs the foundation #8 needs)_
   - Context: today a "source" only exists implicitly as a grouping of `projectKbItems` sharing `(sourceId, metadata.spaceKey)` etc. — there's no row that says "this project has the _Product Handbook_ Confluence space linked". KB imports run synchronously inside the request (`server/src/routes/projects.ts` L362–518 for Confluence, L521–618 for Collibra) and block for the full duration. Meanwhile the ontology pipeline already has a mature async pattern via pgBoss (`server/src/queue/boss.ts` queues `ontology-generation` and `collibra-import`; `server/src/queue/collibra-import-worker.ts` demonstrates progress/stage/cancel via rows on `ontologies`). Reuse that pattern.
   - Plan:
     - **Schema — `server/src/db/schema.ts`:**
       - New enum `integrationSourceKind`: `"confluence_space" | "confluence_subtree" | "collibra_glossary" | "collibra_data_product" | "github_repo"`. (A Confluence "source" is either a space or a subtree rooted at a page — keep the distinction so resync semantics are unambiguous.)
       - New table `integrationSources`:
         - `id uuid`, `projectId uuid fk`, `kind integrationSourceKind`, `displayName text` (e.g. "Product Handbook space"), `externalRef jsonb` (provider-specific stable ref: `{spaceKey}` / `{rootPageId}` / `{glossaryId}` / `{domainId}` / `{owner, repo, ref, paths?}`), `lastSyncAt timestamp`, `lastSyncJobId uuid?`, `itemCount integer default 0`, `createdAt`, `updatedAt`.
         - Unique index on `(projectId, kind, externalRef)` so re-linking the same space doesn't create duplicates.
       - New table `sourceImportJobs` (mirrors `ontologies` status pattern):
         - `id uuid`, `sourceId uuid fk integrationSources onDelete cascade`, `status text` enum `"pending"|"running"|"completed"|"failed"|"cancelled"`, `progress integer default 0`, `progressStage text`, `cancelRequested boolean default false`, `errorMessage text`, `docsCreated integer default 0`, `docsUpdated integer default 0`, `docsSkipped integer default 0`, `startedAt`, `finishedAt`, `createdAt`.
       - Add `sourceId uuid references integrationSources(id) onDelete set null` on `projectKbItems` so each KB item points back to the source that created it. Backfill migration: for existing `origin in ('confluence_page','collibra_glossary','collibra_data_product')` rows, derive `integrationSources` entries by grouping on `metadata.spaceKey` / `metadata.glossaryId` / `metadata.domainId` and assign. Keep `metadata` as-is (don't churn it).
     - **Queue — `server/src/queue/boss.ts`:** register a new queue `"source-import"`.
     - **Worker — new `server/src/queue/source-import-worker.ts`:**
       - Job payload: `{ jobId, sourceId }`.
       - Flow: load `integrationSources` row → `setStage(jobId, 0, "starting")` → dispatch by `kind` to an importer that yields `{ docsCreated, docsUpdated, docsSkipped, progress, stage }` events → persist final counts on `sourceImportJobs` + bump `integrationSources.lastSyncAt`/`itemCount`. Poll `cancelRequested` every 2s like the collibra-import-worker (L99–108) and bail cleanly.
       - Importers are thin adapters around the **existing** code: refactor `kb-upload.ts` `linkCollibraAsset`/`linkCollibraDataProduct` and the Confluence import loop in `routes/projects.ts` L362–518 into library functions in `server/src/services/kb-upload.ts` that take `(projectId, sourceId, externalRef, onProgress)`. **No new business logic** — only extraction + progress callbacks.
     - **Server routes — `server/src/routes/projects.ts`:**
       - Change `POST /:id/kb/confluence` and `POST /:id/kb/collibra` to:
         1. Upsert the `integrationSources` row from the selection.
         2. Create a `sourceImportJobs` row (status=pending).
         3. `boss.send("source-import", { jobId, sourceId })`.
         4. Return `202 Accepted` with `{ sourceId, jobId }`. **Old response shape changes** — update the client.
       - New `GET /:id/sources` → list `integrationSources` rows for the project with latest job summary (status, progress, finishedAt).
       - New `GET /:id/sources/:sourceId/jobs` → recent jobs.
       - New `GET /source-jobs/:jobId` → live status (used by the UI to poll).
       - New `POST /source-jobs/:jobId/cancel` → sets `cancelRequested=true`.
     - **Client types — `client/src/lib/types.ts`:** `IntegrationSource`, `SourceImportJob`, `SourceImportJobStatus`.
     - **Client queries — `client/src/lib/queries.ts`:** `useProjectSources(projectId)`, `useSourceImportJob(jobId)` (polls every 2s while status in `pending|running`), `useCancelSourceImportJob()`. Update `useImportConfluenceToKb`/`useImportCollibraToKb` to return the job id and trigger the polling query on success.
     - **Client UI:**
       - In `client/src/components/ProjectKbPanel.tsx`: new "Linked sources" section listing sources with columns `name | kind | last sync | items | status`. Each row shows a live progress bar while a job is running (read from `useSourceImportJob`) and a Cancel button.
       - `ConfluenceImportDialog.tsx` + `CollibraImportDialog.tsx`: on submit, close the dialog and let the Linked-sources list show the new row with its running job — no blocking spinner inside the dialog.
       - GitHub (from #7, if landed): add its import to the same pipeline; otherwise leave a TODO comment with the exact function hook.
     - **Verify:** (a) starting an import returns immediately; (b) the UI shows a running job with progress; (c) killing the server mid-job → on restart, stale jobs whose pgBoss entry is gone get marked `failed` by a recovery pass (mirror the ontology `recoverStaleJobs` pattern — confirm a symmetric one exists or add it); (d) cancelling halts within ~2s; (e) existing import idempotency (`(sourceId, sourceDocumentId)` dedup) still works — re-running is a no-op.

10. **Resync a linked source** _(was #8 — now thin because #9 carries the weight)_
    - Context: once #9 lands, a resync is just "enqueue another `source-import` job against an existing `integrationSources` row". The dedup via `(sourceId, sourceDocumentId)` on `documents` means unchanged remote content is a no-op; changed pages/assets get new content because the service layer re-fetches every time. For Confluence/Collibra we overwrite `documents.content` when remote version differs — for that we need a cheap change signal.
    - Plan:
      - **Change detection — `server/src/services/kb-upload.ts`:** when linking, compare remote `version` (Confluence `version.number`; Collibra asset `modifiedOn`; GitHub `commitSha` for the path) against the existing `documents.content` hash or a new `documents.sourceVersion text` column. If differs → update `documents.content` + `sourceVersion` (counts as `docsUpdated`); else skip (`docsSkipped`). Add `sourceVersion` column in schema via migration.
      - **Orphan handling:** after a successful resync, items that existed before but were not seen in the new import get their `projectKbItems` row deleted (document left intact — may be referenced by other projects). Behind a `"delete orphans"` checkbox on the Resync confirmation, default on, because most demos want it.
      - **Server route — `server/src/routes/projects.ts`:** `POST /:id/sources/:sourceId/resync` body `{ deleteOrphans?: boolean }` → creates a new `sourceImportJobs` row and enqueues. Rejects if an active job exists for that source (409).
      - **Client UI — `ProjectKbPanel.tsx` linked-sources list:**
        - Each row gets a "Resync" button (disabled when a job is active on that source).
        - Confirmation popover with the "Delete orphans" toggle + the stored `externalRef` summary ("will refresh: space DEMO, rooted at page Handbook").
        - On success, row switches to the running-job state from #9 — same UI, no separate code path.
      - **Scope limits:** no scheduled resync, no webhook-driven resync (out of scope; note in the README). A manual button is enough for the demo.
      - **Verify:** (a) edit a Confluence page remotely → resync → content updates, `docsUpdated: 1`; (b) delete a remote page → resync with orphan-delete → its `projectKbItems` row is gone, `documents` row remains if referenced elsewhere; (c) trigger resync while another is running → 409; (d) cancel a resync mid-flight → partial progress committed, no half-written documents.

11. **Add Tableau integration**
    - Plan: TBD — add Tableau login and integration

12. **Knowledge-document agent**
    - Plan: TBD — add an agent that synthesizes "knowledge documents" from input documents + facts, and exposes them when searching context. **Hard requirement:** every knowledge document MUST always link back to its source document(s) — no orphan synthesis. It needs to be versioned, and I can specify a version when reaching out to the MCP server retrieval and I set one by default
