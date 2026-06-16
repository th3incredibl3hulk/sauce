export interface Document {
  id: string;
  filename: string;
  originalName: string;
  mimeType: string;
  sizeBytes: number;
  createdAt: string;
  content?: string;
  sourceId?: string | null;
  sourceDocumentId?: string | null;
}

export interface CollibraGlossary {
  id: string;
  name: string;
  description: string | null;
  community: string | null;
  assetCount: number;
}

export interface CollibraAssetSummary {
  id: string;
  displayName: string;
  type: string | null;
  status: string | null;
}

export interface CollibraSelection {
  glossaryId: string;
  glossaryName: string;
  assetIds: string[];
}

export interface CollibraDataProductDomain {
  id: string;
  name: string;
  description: string | null;
  community: string | null;
  assetCount: number;
}

export type CollibraKbKind = "glossary" | "data_product";

export interface CollibraKbSelection {
  domainId: string;
  domainName: string;
  assetIds?: string[];
}

export interface ConfluenceSelection {
  pageId: string;
  pageTitle?: string;
  includeChildren: boolean;
}

export interface ConfluencePageInfo {
  id: string;
  title: string;
  spaceKey?: string;
  spaceName?: string;
  url?: string;
}

export interface ConfluenceSearchResult {
  id: string;
  title: string;
  spaceKey?: string;
  spaceName?: string;
  url?: string;
  excerpt?: string;
}

export type OntologyStatus =
  | "pending"
  | "generating"
  | "completed"
  | "failed"
  | "cancelled";

export interface Ontology {
  id: string;
  groupId: string;
  name: string;
  useCase: string;
  pipeline: "direct" | "ner" | "hybrid";
  status: OntologyStatus;
  ttlContent: string | null;
  errorMessage: string | null;
  inputTokens: number | null;
  outputTokens: number | null;
  generationTimeMs: number | null;
  progress: number;
  progressStage: string | null;
  cancelRequested: boolean;
  documentIds?: string[];
  collibraSources?: CollibraSelection[];
  createdAt: string;
  updatedAt: string;
}

export type TripleObjectKind = "iri" | "literal" | "bnode";

export interface Triple {
  subject: string;
  predicate: string;
  object: string;
  objectKind: TripleObjectKind;
  datatype?: string;
  language?: string;
}

export interface ProposalEdit {
  from: Triple;
  to: Triple;
}

export interface PendingProposal {
  id: string;
  conversationId: string;
  summary: string;
  additions: Triple[];
  removals: Triple[];
  edits: ProposalEdit[];
  previewTtl: string | null;
  createdAt: string;
}

export type MessageRole = "user" | "assistant" | "system";

// Matches Anthropic content-block shape. Each message's `content` is an array of blocks.
export type MessageContentBlock =
  | { type: "text"; text: string }
  | { type: "tool_use"; id: string; name: string; input: Record<string, unknown> }
  | { type: "tool_result"; tool_use_id: string; content: string };

export interface Message {
  id: string;
  conversationId: string;
  role: MessageRole;
  content: MessageContentBlock[];
  createdAt: string;
}

export interface Conversation {
  id: string;
  ontologyId: string;
  createdAt: string;
  closedAt: string | null;
  inputTokens: number;
  outputTokens: number;
}

export interface ConversationSnapshot {
  conversation: Conversation;
  messages: Message[];
  pendingProposal: PendingProposal | null;
}

export interface ProvenanceTriple {
  subject: string;
  relation: string;
  object: string;
}

export interface EntityProvenance {
  entityUri: string;
  documentId: string | null;
  filename: string | null;
  sentence: string | null;
  triple: ProvenanceTriple | null;
}

export interface RelationProvenance {
  subjectUri: string;
  predicateUri: string;
  objectUri: string;
  documentId: string | null;
  filename: string | null;
  sentence: string | null;
  triple: ProvenanceTriple | null;
}

export interface OntologyProvenance {
  entities: EntityProvenance[];
  relations: RelationProvenance[];
}

export type KbItemOrigin =
  | "linked_file"
  | "linked_folder"
  | "local_md"
  | "confluence_page"
  | "collibra_glossary"
  | "collibra_data_product";

export interface KbItemMetadata {
  source?: "confluence" | "collibra";
  // Confluence fields
  confluencePageId?: string;
  confluenceParentPageId?: string | null;
  confluenceRootPageId?: string;
  confluenceSpaceKey?: string | null;
  confluenceUrl?: string | null;
  isRoot?: boolean;
  // Collibra fields
  kind?: CollibraKbKind;
  domainId?: string;
  domainName?: string;
  assetId?: string;
  assetType?: string | null;
  assetUrl?: string;
  rootAssetId?: string;
  parentAssetId?: string;
  columnCount?: number;
}

export interface ProjectKbItem {
  itemId: string;
  documentId: string;
  sourceId: string | null;
  folderPath: string | null;
  origin: KbItemOrigin;
  originalName: string;
  mimeType: string;
  sizeBytes: number;
  createdAt: string;
  metadata?: KbItemMetadata | null;
}

export type IntegrationSourceKind =
  | "confluence_page"
  | "collibra_glossary"
  | "collibra_data_product";

export type SourceImportJobStatus =
  | "pending"
  | "running"
  | "completed"
  | "failed"
  | "cancelled";

export interface SourceImportJob {
  id: string;
  sourceId: string;
  status: SourceImportJobStatus;
  progress: number;
  progressStage: string | null;
  cancelRequested: boolean;
  errorMessage: string | null;
  docsCreated: number;
  docsUpdated: number;
  docsSkipped: number;
  startedAt: string | null;
  finishedAt: string | null;
  createdAt: string;
}

export interface IntegrationSource {
  id: string;
  projectId: string;
  kind: IntegrationSourceKind;
  displayName: string;
  externalRef: Record<string, unknown>;
  lastSyncAt: string | null;
  lastSyncJobId: string | null;
  itemCount: number;
  createdAt: string;
  updatedAt: string;
  latestJob: SourceImportJob | null;
}

export interface ProjectOntologyGroupSummary {
  groupId: string;
  name: string;
  runs: { id: string; pipeline: string; status: string }[];
}

export interface Project {
  id: string;
  name: string;
  description: string | null;
  ontologyGroupId: string | null;
  mcpActive: boolean;
  mcpInstructions: string | null;
  adminMcpActive: boolean;
  adminMcpInstructions: string | null;
  enabledTools: string[];
  createdAt: string;
  updatedAt: string;
}

export interface McpTool {
  name: string;
  description: string;
  inputSchema: unknown;
  enabled: boolean;
}

export interface McpCallLog {
  id: string;
  projectId: string;
  toolName: string;
  args: Record<string, unknown>;
  result: unknown | null;
  errorMessage: string | null;
  durationMs: number;
  createdAt: string;
}

export interface ProjectDetail extends Project {
  kbItems: ProjectKbItem[];
  ontologyGroup: ProjectOntologyGroupSummary | null;
  sources: IntegrationSource[];
}

export interface KbSearchHit {
  documentId: string;
  name: string;
  folderPath: string | null;
  snippet: string;
  score: number;
}

export interface OntologySearchHit {
  ontologyId: string;
  pipeline: string;
  snippet: string;
  score: number;
}

export interface FactSearchHit {
  factId: string;
  text: string;
  snippet: string;
  score: number;
}

export interface ContextResult {
  kb: KbSearchHit[];
  ontology: OntologySearchHit[] | null;
  facts: FactSearchHit[];
}

export type FactStatus = "ready" | "suggested";
export type FactOrigin = "ui" | "api";

// A Fact is a plain-English sentence asserted about the project.
export interface Fact {
  id: string;
  projectId: string;
  text: string;
  status: FactStatus;
  origin: FactOrigin;
  createdAt: string;
  updatedAt: string;
}

// ---------- Warnings ----------

export type WarningLevel = "error" | "warning" | "info";
export type WarningTargetType = "fact" | "document";

export interface ProjectWarning {
  id: string;
  projectId: string;
  targetType: WarningTargetType;
  targetId: string;
  level: WarningLevel;
  category: string;
  message: string;
  lineNumber: number | null;
  createdAt: string;
  updatedAt: string;
}

// ---------- Skills ----------

export type SkillStatus = "draft" | "published";

export type KbVersionStatus = "draft" | "published" | "archived";

export interface KbVersion {
  id: string;
  projectId: string;
  label: string;
  status: KbVersionStatus;
  parentVersionId: string | null;
  publishedAt: string | null;
  createdAt: string;
  updatedAt: string;
}

export interface KbVersionsResponse {
  defaultVersionId: string | null;
  versions: KbVersion[];
}

export interface SkillSummary {
  id: string;
  name: string;
  displayName: string;
  description: string;
  projectId: string | null;
  latestPublishedVersionId: string | null;
  currentVersionId: string | null;
  updatedAt: string;
  score?: number;
}

export interface SkillVersionSummary {
  id: string;
  version: string;
  status: SkillStatus;
  publishedAt: string | null;
  createdAt: string;
  updatedAt: string;
}

export interface SkillDetail extends SkillSummary {
  frontmatter: Record<string, unknown>;
  createdAt: string;
  versions: SkillVersionSummary[];
}

export interface SkillFileEntry {
  id: string;
  path: string;
  mimeType: string;
  sizeBytes: number;
  updatedAt: string;
}

export interface SkillVersionDetail extends SkillVersionSummary {
  skillId: string;
  frontmatter: Record<string, unknown>;
  files: SkillFileEntry[];
}

export interface SkillFileContent {
  id: string;
  path: string;
  content: string | null;
  binaryContent: string | null;
  mimeType: string;
  sizeBytes: number;
  updatedAt: string;
}

export interface MarketplaceSettings {
  id: string;
  enabled: boolean;
  marketplaceName: string;
  description: string | null;
  ownerName: string | null;
  ownerEmail: string | null;
  updatedAt: string;
  marketplaceUrl: string | null;
}

export interface AppliedChangeSet {
  id: string;
  ontologyId: string;
  conversationId: string | null;
  summary: string;
  additions: Triple[];
  removals: Triple[];
  edits: ProposalEdit[];
  inputTokens: number;
  outputTokens: number;
  appliedAt: string;
}

export type IntegrationProvider = "confluence" | "collibra" | "github";

export interface ConfluenceIntegrationFields {
  baseUrl: string;
  email: string;
  hasApiToken: boolean;
}

export interface CollibraIntegrationFields {
  baseUrl: string;
  oauthClientId: string;
  hasOauthClientSecret: boolean;
  username: string;
  hasPassword: boolean;
}

export interface GithubIntegrationFields {
  sshKeyPath: string;
  hasSshKey: boolean;
  knownHostsPath: string;
}

export interface IntegrationStatus {
  configured: boolean;
  connected: boolean;
  lastCheckedAt: string | null;
  lastError: string | null;
  fields:
    | ConfluenceIntegrationFields
    | CollibraIntegrationFields
    | GithubIntegrationFields;
}

export interface IntegrationsStatusMap {
  confluence: IntegrationStatus;
  collibra: IntegrationStatus;
  github: IntegrationStatus;
}

export interface ConfluenceConfigInput {
  baseUrl?: string;
  email?: string;
  apiToken?: string;
}

export interface CollibraConfigInput {
  baseUrl?: string;
  oauthClientId?: string;
  oauthClientSecret?: string;
  username?: string;
  password?: string;
}

export interface GithubConfigInput {
  sshKey?: string;
  sshKeyPath?: string;
  knownHostsPath?: string;
}

export type IntegrationConfigInput =
  | ConfluenceConfigInput
  | CollibraConfigInput
  | GithubConfigInput;
