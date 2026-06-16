import { pgTable, uuid, text, timestamp, integer, pgEnum, jsonb, boolean, uniqueIndex, customType } from "drizzle-orm/pg-core";
import { sql } from "drizzle-orm";

// Custom tsvector type — drizzle doesn't have one natively. Column is populated by a
// GENERATED ALWAYS expression created in init-search.ts, so it's read-only from the app.
const tsvector = customType<{ data: string; notNull: false }>({
  dataType() {
    return "tsvector";
  },
});

export const ontologyStatusEnum = pgEnum("ontology_status", [
  "pending",
  "generating",
  "completed",
  "failed",
  "cancelled",
]);

export const pipelineEnum = pgEnum("pipeline", ["direct", "ner", "hybrid"]);

export const provenanceKindEnum = pgEnum("provenance_kind", ["entity", "relation"]);

export const messageRoleEnum = pgEnum("message_role", [
  "user",
  "assistant",
  "system",
]);

export const kbItemOriginEnum = pgEnum("kb_item_origin", [
  "linked_file",
  "linked_folder",
  "local_md",
  "confluence_page",
  "collibra_glossary",
  "collibra_data_product",
]);

// Documents are immutable: content never changes after insert. When a sync
// detects changed content for the same (sourceId, sourceDocumentId) pair we
// insert a new row — keeping the old content around for any version still
// referencing it. Dedup is by content hash so unchanged re-syncs reuse rows.
export const documents = pgTable(
  "documents",
  {
    id: uuid("id").defaultRandom().primaryKey(),
    filename: text("filename").notNull(),
    originalName: text("original_name").notNull(),
    mimeType: text("mime_type").notNull().default("text/markdown"),
    sizeBytes: integer("size_bytes").notNull(),
    content: text("content").notNull(),
    contentHash: text("content_hash"),
    sourceId: text("source_id"),
    sourceDocumentId: text("source_document_id"),
    documentClass: text("document_class"),
    tsv: tsvector("tsv"),
    createdAt: timestamp("created_at").defaultNow().notNull(),
  },
  (t) => ({
    sourceIdx: uniqueIndex("documents_source_hash_unique")
      .on(t.sourceId, t.sourceDocumentId, t.contentHash)
      .where(sql`${t.sourceId} IS NOT NULL AND ${t.sourceDocumentId} IS NOT NULL AND ${t.contentHash} IS NOT NULL`),
  })
);

export const ontologies = pgTable("ontologies", {
  id: uuid("id").defaultRandom().primaryKey(),
  groupId: uuid("group_id").defaultRandom().notNull(),
  name: text("name").notNull(),
  useCase: text("use_case").notNull(),
  pipeline: pipelineEnum("pipeline").notNull().default("direct"),
  status: ontologyStatusEnum("status").default("pending").notNull(),
  ttlContent: text("ttl_content"),
  errorMessage: text("error_message"),
  inputTokens: integer("input_tokens"),
  outputTokens: integer("output_tokens"),
  generationTimeMs: integer("generation_time_ms"),
  progress: integer("progress").default(0).notNull(),
  progressStage: text("progress_stage"),
  cancelRequested: boolean("cancel_requested").default(false).notNull(),
  createdAt: timestamp("created_at").defaultNow().notNull(),
  updatedAt: timestamp("updated_at").defaultNow().notNull(),
});

export const ontologyDocuments = pgTable("ontology_documents", {
  id: uuid("id").defaultRandom().primaryKey(),
  ontologyId: uuid("ontology_id")
    .notNull()
    .references(() => ontologies.id, { onDelete: "cascade" }),
  documentId: uuid("document_id")
    .notNull()
    .references(() => documents.id, { onDelete: "cascade" }),
});

export const conversations = pgTable("conversations", {
  id: uuid("id").defaultRandom().primaryKey(),
  ontologyId: uuid("ontology_id")
    .notNull()
    .references(() => ontologies.id, { onDelete: "cascade" }),
  createdAt: timestamp("created_at").defaultNow().notNull(),
  closedAt: timestamp("closed_at"),
  inputTokens: integer("input_tokens").default(0).notNull(),
  outputTokens: integer("output_tokens").default(0).notNull(),
});

export const messages = pgTable("messages", {
  id: uuid("id").defaultRandom().primaryKey(),
  conversationId: uuid("conversation_id")
    .notNull()
    .references(() => conversations.id, { onDelete: "cascade" }),
  role: messageRoleEnum("role").notNull(),
  content: jsonb("content").notNull(),
  createdAt: timestamp("created_at").defaultNow().notNull(),
});

export const pendingProposals = pgTable("pending_proposals", {
  id: uuid("id").defaultRandom().primaryKey(),
  conversationId: uuid("conversation_id")
    .notNull()
    .unique()
    .references(() => conversations.id, { onDelete: "cascade" }),
  summary: text("summary").notNull(),
  additions: jsonb("additions").notNull(),
  removals: jsonb("removals").notNull(),
  edits: jsonb("edits").notNull(),
  createdAt: timestamp("created_at").defaultNow().notNull(),
});

export const entityProvenance = pgTable("entity_provenance", {
  id: uuid("id").defaultRandom().primaryKey(),
  ontologyId: uuid("ontology_id")
    .notNull()
    .references(() => ontologies.id, { onDelete: "cascade" }),
  kind: provenanceKindEnum("kind").notNull(),
  entityUri: text("entity_uri"),
  subjectUri: text("subject_uri"),
  predicateUri: text("predicate_uri"),
  objectUri: text("object_uri"),
  documentId: uuid("document_id").references(() => documents.id, {
    onDelete: "cascade",
  }),
  sentence: text("sentence"),
  triple: jsonb("triple"),
  createdAt: timestamp("created_at").defaultNow().notNull(),
});

export const ontologyCollibraSources = pgTable("ontology_collibra_sources", {
  id: uuid("id").defaultRandom().primaryKey(),
  ontologyId: uuid("ontology_id")
    .notNull()
    .references(() => ontologies.id, { onDelete: "cascade" }),
  glossaryId: text("glossary_id").notNull(),
  glossaryName: text("glossary_name").notNull(),
  assetIds: jsonb("asset_ids").notNull(),
  selectedAt: timestamp("selected_at").defaultNow().notNull(),
});

export const projects = pgTable("projects", {
  id: uuid("id").defaultRandom().primaryKey(),
  name: text("name").notNull(),
  description: text("description"),
  ontologyGroupId: uuid("ontology_group_id"),
  mcpActive: boolean("mcp_active").default(true).notNull(),
  mcpInstructions: text("mcp_instructions"),
  adminMcpActive: boolean("admin_mcp_active").default(true).notNull(),
  adminMcpInstructions: text("admin_mcp_instructions"),
  enabledTools: jsonb("enabled_tools")
    .$type<string[]>()
    .default(sql`'["search_context","suggest_fact"]'::jsonb`)
    .notNull(),
  // The version served by the user-facing MCP when no ?version param is given.
  // Null only for projects with no published version yet. FK is not declared
  // here to avoid a circular reference with projectKbVersions; the column is
  // constrained at the DB level via the migration.
  defaultVersionId: uuid("default_version_id"),
  createdAt: timestamp("created_at").defaultNow().notNull(),
  updatedAt: timestamp("updated_at").defaultNow().notNull(),
});

export const mcpCallLogs = pgTable("mcp_call_logs", {
  id: uuid("id").defaultRandom().primaryKey(),
  projectId: uuid("project_id")
    .notNull()
    .references(() => projects.id, { onDelete: "cascade" }),
  toolName: text("tool_name").notNull(),
  args: jsonb("args").notNull(),
  result: jsonb("result"),
  errorMessage: text("error_message"),
  durationMs: integer("duration_ms").notNull(),
  createdAt: timestamp("created_at").defaultNow().notNull(),
});

export const projectKbVersionStatusEnum = pgEnum("project_kb_version_status", [
  "draft",
  "published",
  "archived",
]);

// A version is a named snapshot of a project's KB. At most one draft per
// project is open at a time (enforced by partial unique index created in the
// version init step). Drafts receive sync writes; publishing freezes them and
// sets projects.defaultVersionId.
export const projectKbVersions = pgTable(
  "project_kb_versions",
  {
    id: uuid("id").defaultRandom().primaryKey(),
    projectId: uuid("project_id")
      .notNull()
      .references(() => projects.id, { onDelete: "cascade" }),
    label: text("label").notNull(),
    status: projectKbVersionStatusEnum("status").notNull().default("draft"),
    parentVersionId: uuid("parent_version_id"),
    publishedAt: timestamp("published_at"),
    createdAt: timestamp("created_at").defaultNow().notNull(),
    updatedAt: timestamp("updated_at").defaultNow().notNull(),
  },
  (t) => ({
    labelUnique: uniqueIndex("project_kb_versions_project_label_unique").on(
      t.projectId,
      t.label
    ),
  })
);

export const projectKbItems = pgTable(
  "project_kb_items",
  {
    id: uuid("id").defaultRandom().primaryKey(),
    projectId: uuid("project_id")
      .notNull()
      .references(() => projects.id, { onDelete: "cascade" }),
    versionId: uuid("version_id").references(() => projectKbVersions.id, {
      onDelete: "cascade",
    }),
    documentId: uuid("document_id")
      .notNull()
      .references(() => documents.id, { onDelete: "cascade" }),
    sourceId: uuid("source_id"),
    folderPath: text("folder_path"),
    origin: kbItemOriginEnum("origin").notNull().default("linked_file"),
    metadata: jsonb("metadata"),
    createdAt: timestamp("created_at").defaultNow().notNull(),
  },
  (t) => ({
    uniqVersionDoc: uniqueIndex("project_kb_items_version_document_unique").on(
      t.versionId,
      t.documentId
    ),
  })
);

// An integration source is a first-class record of "project X has linked
// source Y from provider Z". Items imported from it get their sourceId set.
// Ingestion runs async via sourceImportJobs.
export const integrationSourceKindEnum = pgEnum("integration_source_kind", [
  "confluence_page",
  "collibra_glossary",
  "collibra_data_product",
]);

export const sourceImportJobStatusEnum = pgEnum("source_import_job_status", [
  "pending",
  "running",
  "completed",
  "failed",
  "cancelled",
]);

export const integrationSources = pgTable(
  "integration_sources",
  {
    id: uuid("id").defaultRandom().primaryKey(),
    projectId: uuid("project_id")
      .notNull()
      .references(() => projects.id, { onDelete: "cascade" }),
    kind: integrationSourceKindEnum("kind").notNull(),
    displayName: text("display_name").notNull(),
    externalRef: jsonb("external_ref").notNull(),
    externalRefKey: text("external_ref_key").notNull(),
    lastSyncAt: timestamp("last_sync_at"),
    lastSyncJobId: uuid("last_sync_job_id"),
    itemCount: integer("item_count").default(0).notNull(),
    createdAt: timestamp("created_at").defaultNow().notNull(),
    updatedAt: timestamp("updated_at").defaultNow().notNull(),
  },
  (t) => ({
    uniqSource: uniqueIndex("integration_sources_project_kind_ref_unique").on(
      t.projectId,
      t.kind,
      t.externalRefKey
    ),
  })
);

export const sourceImportJobs = pgTable("source_import_jobs", {
  id: uuid("id").defaultRandom().primaryKey(),
  sourceId: uuid("source_id")
    .notNull()
    .references(() => integrationSources.id, { onDelete: "cascade" }),
  status: sourceImportJobStatusEnum("status").default("pending").notNull(),
  progress: integer("progress").default(0).notNull(),
  progressStage: text("progress_stage"),
  cancelRequested: boolean("cancel_requested").default(false).notNull(),
  errorMessage: text("error_message"),
  docsCreated: integer("docs_created").default(0).notNull(),
  docsUpdated: integer("docs_updated").default(0).notNull(),
  docsSkipped: integer("docs_skipped").default(0).notNull(),
  startedAt: timestamp("started_at"),
  finishedAt: timestamp("finished_at"),
  createdAt: timestamp("created_at").defaultNow().notNull(),
});

// Facts are plain-English assertions about a project. Created by admins (UI)
// or suggested by agents (API). BM25-indexed via the tsvector column so
// search_context can retrieve them alongside KB documents.
export const factStatusEnum = pgEnum("fact_status", ["ready", "suggested"]);
export const factOriginEnum = pgEnum("fact_origin", ["ui", "api"]);

export const projectFacts = pgTable("project_facts", {
  id: uuid("id").defaultRandom().primaryKey(),
  projectId: uuid("project_id")
    .notNull()
    .references(() => projects.id, { onDelete: "cascade" }),
  text: text("text").notNull(),
  status: factStatusEnum("status").notNull(),
  origin: factOriginEnum("origin").notNull(),
  tsv: tsvector("tsv"),
  createdAt: timestamp("created_at").defaultNow().notNull(),
  updatedAt: timestamp("updated_at").defaultNow().notNull(),
});

// Warnings/errors attached polymorphically to a fact or source document.
// No agent generates these yet — only the UI creates/deletes them. Category is a
// free-form string so callers can use values like "Duplication", "Ontology misalignment".
export const warningLevelEnum = pgEnum("warning_level", [
  "error",
  "warning",
  "info",
]);
export const warningTargetTypeEnum = pgEnum("warning_target_type", [
  "fact",
  "triple",
  "document",
]);

export const projectWarnings = pgTable("project_warnings", {
  id: uuid("id").defaultRandom().primaryKey(),
  projectId: uuid("project_id")
    .notNull()
    .references(() => projects.id, { onDelete: "cascade" }),
  targetType: warningTargetTypeEnum("target_type").notNull(),
  targetId: uuid("target_id").notNull(),
  level: warningLevelEnum("level").notNull(),
  category: text("category").notNull(),
  message: text("message").notNull(),
  lineNumber: integer("line_number"),
  createdAt: timestamp("created_at").defaultNow().notNull(),
  updatedAt: timestamp("updated_at").defaultNow().notNull(),
});

export const appliedChangeSets = pgTable("applied_change_sets", {
  id: uuid("id").defaultRandom().primaryKey(),
  ontologyId: uuid("ontology_id")
    .notNull()
    .references(() => ontologies.id, { onDelete: "cascade" }),
  conversationId: uuid("conversation_id").references(() => conversations.id, {
    onDelete: "set null",
  }),
  summary: text("summary").notNull(),
  additions: jsonb("additions").notNull(),
  removals: jsonb("removals").notNull(),
  edits: jsonb("edits").notNull(),
  inputTokens: integer("input_tokens").notNull(),
  outputTokens: integer("output_tokens").notNull(),
  appliedAt: timestamp("applied_at").defaultNow().notNull(),
});

// Skills are Claude Code skill packages (SKILL.md + supporting files).
// A skill has versions (draft/published) and each version has a file tree.
// Skills can be generic (projectId null) or bound to a project.
export const skillStatusEnum = pgEnum("skill_status", ["draft", "published"]);

export const skills = pgTable(
  "skills",
  {
    id: uuid("id").defaultRandom().primaryKey(),
    name: text("name").notNull(),
    displayName: text("display_name").notNull(),
    description: text("description").notNull(),
    projectId: uuid("project_id").references(() => projects.id, {
      onDelete: "set null",
    }),
    frontmatter: jsonb("frontmatter").notNull().default(sql`'{}'::jsonb`),
    currentVersionId: uuid("current_version_id"),
    latestPublishedVersionId: uuid("latest_published_version_id"),
    tsv: tsvector("tsv"),
    createdAt: timestamp("created_at").defaultNow().notNull(),
    updatedAt: timestamp("updated_at").defaultNow().notNull(),
  },
  (t) => ({
    nameUnique: uniqueIndex("skills_name_unique").on(t.name),
  })
);

export const skillVersions = pgTable(
  "skill_versions",
  {
    id: uuid("id").defaultRandom().primaryKey(),
    skillId: uuid("skill_id")
      .notNull()
      .references(() => skills.id, { onDelete: "cascade" }),
    version: text("version").notNull(),
    status: skillStatusEnum("status").notNull().default("draft"),
    frontmatter: jsonb("frontmatter").notNull().default(sql`'{}'::jsonb`),
    publishedAt: timestamp("published_at"),
    createdAt: timestamp("created_at").defaultNow().notNull(),
    updatedAt: timestamp("updated_at").defaultNow().notNull(),
  },
  (t) => ({
    skillVersionUnique: uniqueIndex("skill_versions_skill_version_unique").on(
      t.skillId,
      t.version
    ),
  })
);

export const skillFiles = pgTable(
  "skill_files",
  {
    id: uuid("id").defaultRandom().primaryKey(),
    versionId: uuid("version_id")
      .notNull()
      .references(() => skillVersions.id, { onDelete: "cascade" }),
    path: text("path").notNull(),
    content: text("content"),
    binaryContent: text("binary_content"),
    mimeType: text("mime_type").notNull().default("text/plain"),
    sizeBytes: integer("size_bytes").notNull().default(0),
    createdAt: timestamp("created_at").defaultNow().notNull(),
    updatedAt: timestamp("updated_at").defaultNow().notNull(),
  },
  (t) => ({
    versionPathUnique: uniqueIndex("skill_files_version_path_unique").on(
      t.versionId,
      t.path
    ),
  })
);

export const integrationProviderEnum = pgEnum("integration_provider", [
  "confluence",
  "collibra",
  "github",
]);

export const integrationCredentials = pgTable("integration_credentials", {
  provider: integrationProviderEnum("provider").primaryKey(),
  config: jsonb("config").notNull(),
  lastCheckedAt: timestamp("last_checked_at"),
  lastError: text("last_error"),
  updatedAt: timestamp("updated_at").defaultNow().notNull(),
});

// Singleton row controlling the plugin marketplace exposed by this server.
export const marketplaceSettings = pgTable("marketplace_settings", {
  id: text("id").primaryKey().default("singleton"),
  enabled: boolean("enabled").notNull().default(false),
  marketplaceName: text("marketplace_name").notNull().default("context-studio"),
  description: text("description"),
  ownerName: text("owner_name"),
  ownerEmail: text("owner_email"),
  updatedAt: timestamp("updated_at").defaultNow().notNull(),
});
