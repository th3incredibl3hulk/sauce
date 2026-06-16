# Plan: Project Scoping, Curation Queue, and Unstructured Concept Curation

## Context

The context engine currently operates as a flat, single-tenant graph. Three features are needed to make it usable for a real user workflow:

1. **Project-based graph scoping** -- so a user's Claude Code connects to one project's graph at a time
2. **Curation pending queue** -- so ontology mutations get reviewed before taking effect
3. **Unstructured concept curation** -- so new concepts can be proposed from free text and matched against existing graph nodes

**Critical constraint**: All agent mutations flow through the `Publish` endpoint. No new mutation paths.

---

## Phase 1: Schema + Models

**Single migration, new model files, extend PublishRequest.**

### `internal/store/migrations/002_projects_and_curation.sql` (NEW)

```sql
-- Projects
CREATE TABLE IF NOT EXISTS projects (
    id          TEXT PRIMARY KEY,
    domain_slug TEXT NOT NULL REFERENCES nodes(slug),
    name        TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Scope nodes to projects (NULL project_id = domain-level, always visible)
ALTER TABLE nodes ADD COLUMN IF NOT EXISTS project_id TEXT REFERENCES projects(id);
CREATE INDEX IF NOT EXISTS idx_nodes_project ON nodes(project_id);

-- Curation queue
CREATE TABLE IF NOT EXISTS curation_queue (
    id          SERIAL PRIMARY KEY,
    project_id  TEXT REFERENCES projects(id),
    op          TEXT NOT NULL,
    payload     JSONB NOT NULL,
    status      TEXT NOT NULL DEFAULT 'pending',
    proposed_by TEXT NOT NULL DEFAULT '',
    proposed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    reviewed_by TEXT NOT NULL DEFAULT '',
    reviewed_at TIMESTAMPTZ,
    review_note TEXT NOT NULL DEFAULT '',
    source      TEXT NOT NULL DEFAULT 'manual'
);

CREATE INDEX IF NOT EXISTS idx_curation_status ON curation_queue(status);
CREATE INDEX IF NOT EXISTS idx_curation_project ON curation_queue(project_id);
```

Design: `project_id` on nodes (nullable). NULL = domain-level (always visible). When querying with a project scope, you see domain-level + your project's nodes. Edges inherit scope from their endpoints.

### `internal/models/project.go` (NEW)

```go
type Project struct {
    ID          string `json:"id"`
    DomainSlug  string `json:"domainSlug"`
    Name        string `json:"name"`
    Description string `json:"description,omitempty"`
}
```

### `internal/models/curation.go` (NEW)

```go
type CurationEntry struct {
    ID         int        `json:"id"`
    ProjectID  string     `json:"projectId,omitempty"`
    Op         string     `json:"op"`
    Operation  Operation  `json:"operation"`
    Status     string     `json:"status"`       // pending | approved | rejected
    ProposedBy string     `json:"proposedBy"`
    ProposedAt time.Time  `json:"proposedAt"`
    ReviewedBy string     `json:"reviewedBy,omitempty"`
    ReviewedAt *time.Time `json:"reviewedAt,omitempty"`
    ReviewNote string     `json:"reviewNote,omitempty"`
    Source     string     `json:"source"`        // manual | agent | curation-pipeline
}
```

### `internal/models/response.go` (MODIFY)

Add to PublishRequest:
- `ProjectID string` -- scope operations to a project
- `ProposedBy string` -- who proposed
- `Source string` -- "agent", "manual", etc.

Add to PublishResponse:
- `Queued int` -- count of items queued (when curation is on)

---

## Phase 2: Store + Curation-Aware Publish

**Extend Store interface. Make Publish a routing gateway.**

### `internal/store/store.go` (MODIFY)

New methods:
```
PutProject, GetProject, ListProjects
EnqueueCuration, GetCurationEntry, ListCurationQueue, UpdateCurationStatus
```

### `internal/store/postgres.go` (MODIFY)

Implement all new Store methods. Key: `EnqueueCuration` serializes the Operation to JSONB and inserts into `curation_queue`.

### `internal/store/fake.go` (MODIFY)

In-memory implementations for tests.

### `internal/config/config.go` (MODIFY)

New env vars:
- `CE_CURATION_ENABLED` (bool, default false)
- `CE_PROJECT_ID` (string, default "")

### `internal/api/handlers.go` (MODIFY)

**The key change.** Extract `applyOperation(g, op) bool` from the current publish switch. Then:

```
handlePublish(g, store, cfg):
  if cfg.CurationEnabled && store != nil:
    for each op -> store.EnqueueCuration(...)
    respond 202 {queued: N, status: "queued"}
  else:
    for each op -> applyOperation(g, op)
    respond 200 {applied: N, status: "ok"}
```

New handler: `handleCurationReview(g, store)`:
- `POST /api/v1/curation/{id}/review` with `{action: "approve"|"reject"}`
- On approve: `applyOperation(g, entry.Operation)` + `g.SyncToStore(ctx)`
- Update curation entry status

New handler: `handleCurationList(store)`:
- `GET /api/v1/curation?status=pending&project_id=X`

### `internal/api/router.go` (MODIFY)

New routes:
```
GET  /api/v1/curation             -- list queue
POST /api/v1/curation/{id}/review -- approve/reject
GET  /api/v1/projects             -- list projects
POST /api/v1/projects             -- create project
```

---

## Phase 3: Project Scoping + MCP Publish Tool

**Filter graph queries by project. Add `publish` to MCP tools.**

### `internal/graph/graph.go` (MODIFY)

Add project scope:
```go
type ProjectScope struct {
    ProjectID string
    NodeSlugs map[string]bool // loaded from DB at startup
}
```

- `LoadProjectScope(ctx, projectID)` -- populates from store (nodes where project_id=X or project_id IS NULL)
- `nodeInScope(slug) bool` -- Domain/Person nodes always in scope; Concept nodes checked against scope
- Filter applied in: `Search`, `Resolve`, `EdgesFrom`, `EdgesTo`
- When no scope is set, everything visible (backward compatible)

### `cmd/server/main.go` (MODIFY)

If `cfg.ProjectID != ""`, call `g.LoadProjectScope(ctx, cfg.ProjectID)` after loading from store.

### `cmd/server/mcp.go` (MODIFY)

Add `publish` tool to `mcpTools` array:
```json
{
  "name": "publish",
  "description": "Propose changes to the knowledge graph...",
  "inputSchema": { operations array with op + node/edge/action }
}
```

Add to `handleToolCall` switch. The handler constructs a `PublishRequest` and routes through the same curation-aware logic. Needs store + config passed to `runMCP`.

Update `runMCP(g *graph.Graph)` signature to `runMCP(g *graph.Graph, mcpCfg *MCPConfig)`.

---

## Phase 4: Unstructured Concept Curation

**Extract concepts from text, match against graph, produce Publish operations.**

### `internal/ontology/curator.go` (NEW)

```go
type CurateRequest struct {
    Text      string `json:"text"`
    ProjectID string `json:"projectId,omitempty"`
    DryRun    bool   `json:"dry_run"`
}

type CurateResult struct {
    Operations []models.Operation `json:"operations"`
    Matched    []MatchedConcept   `json:"matched"`   // modifications to existing
    Created    []string           `json:"created"`    // new concept slugs
}
```

Pipeline:
1. **Extract**: LLM extracts concept candidates from text (name, definition, domain, relationships)
2. **Match**: For each candidate, `g.Search()` against existing nodes. Above threshold = modify existing. Below = create new.
3. **Generate ops**: Modifications -> `add-node` (upsert). New -> `add-node` + `add-edge` (memberOf domain).
4. **Route through Publish**: The ops are returned and/or submitted as a PublishRequest (which respects curation mode).

### `internal/ontology/extractor.go` (NEW)

Separate interface from Proposer (cleaner than extending it):
```go
type ConceptExtractor interface {
    ExtractConcepts(ctx context.Context, text string) ([]ExtractedConcept, error)
}
```

### `internal/api/handlers.go` + `router.go` (MODIFY)

New route: `POST /api/v1/curate`

### `cmd/server/mcp.go` (MODIFY)

Add `curate` as system action under `execute`.

---

## Dependency Graph

```
Phase 1 (schema + models)
    |
Phase 2 (store + curation publish)
    |
    +--> Phase 3 (project scoping + MCP publish)
    |
    +--> Phase 4 (unstructured curation)
```

Phases 3 and 4 are independent and can be built in parallel.

---

## Files Summary

| File | Phase | Action |
|------|-------|--------|
| `internal/store/migrations/002_projects_and_curation.sql` | 1 | NEW |
| `internal/models/project.go` | 1 | NEW |
| `internal/models/curation.go` | 1 | NEW |
| `internal/models/response.go` | 1 | MODIFY |
| `internal/store/store.go` | 2 | MODIFY |
| `internal/store/postgres.go` | 2 | MODIFY |
| `internal/store/fake.go` | 2 | MODIFY |
| `internal/config/config.go` | 2 | MODIFY |
| `internal/api/handlers.go` | 2, 3, 4 | MODIFY |
| `internal/api/router.go` | 2, 3, 4 | MODIFY |
| `internal/graph/graph.go` | 3 | MODIFY |
| `cmd/server/main.go` | 3 | MODIFY |
| `cmd/server/mcp.go` | 3, 4 | MODIFY |
| `internal/ontology/curator.go` | 4 | NEW |
| `internal/ontology/extractor.go` | 4 | NEW |

---

## Phase 5: Glaze UI Updates

**Activate curation + projects in the frontend.**

### `poc/glaze/src/api.ts` (MODIFY)
- Add `Project` and `CurateResponse` interfaces
- Add `api.projects.list()` and `api.projects.create()` endpoints
- Add `api.curate(text, projectId, dryRun)` endpoint

### `poc/glaze/src/store.ts` (MODIFY)
- Add `projects` and `activeProjectId` state
- Add `loadProjects()` and `setActiveProject()` actions
- Trigger `loadProjects()` alongside `loadCuration()` on mount

### `poc/glaze/src/components/AgentAlerts.tsx` (MODIFY)
- Replace disabled "Curate from Unstructured Data" placeholder with working `CurateInput` component
- Expandable text area with submit button, calls `api.curate()`, reloads graph

### `poc/glaze/src/App.tsx` (MODIFY)
- Add project switcher dropdown in the top bar (between logo and connection status)
- Shows when projects exist, allows selecting "All projects" or a specific project

---

## Verification

1. **Phase 2**: `curl -X POST /api/v1/publish` with `CURATION_ENABLED=true` -> returns 202 with `queued: N`. Then `GET /api/v1/curation?status=pending` shows entries. `POST /api/v1/curation/1/review` with approve -> node appears in graph.
2. **Phase 3**: Start MCP with `CE_PROJECT_ID=finance-data`. Search only returns finance-scoped + domain nodes. MCP `publish` tool queues changes.
3. **Phase 4**: `POST /api/v1/curate` with text -> returns operations with matched/created concepts. Operations appear in curation queue.
4. **Phase 5**: Open Glaze UI, see project dropdown in top bar. Click "Curate from Unstructured Data" in curation panel, paste text, click Extract — operations appear in queue.
