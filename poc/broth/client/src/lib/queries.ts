import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { apiFetch } from "./api";
import { uploadFileWithProgress } from "./upload";
import type {
  Document,
  Ontology,
  ConversationSnapshot,
  AppliedChangeSet,
  OntologyProvenance,
  CollibraGlossary,
  CollibraAssetSummary,
  CollibraSelection,
  CollibraDataProductDomain,
  CollibraKbKind,
  CollibraKbSelection,
  ConfluenceSelection,
  ConfluencePageInfo,
  ConfluenceSearchResult,
  Project,
  ProjectDetail,
  ContextResult,
  ProjectKbItem,
  McpTool,
  McpCallLog,
  Fact,
  FactStatus,
  SkillSummary,
  SkillDetail,
  SkillVersionDetail,
  SkillFileContent,
  SkillStatus,
  MarketplaceSettings,
  ProjectWarning,
  WarningLevel,
  WarningTargetType,
  IntegrationProvider,
  IntegrationStatus,
  IntegrationsStatusMap,
  IntegrationConfigInput,
  SourceImportJob,
  KbVersionsResponse,
} from "./types";

const UPLOAD_CONCURRENCY = 5;

export type FileUploadStatus = "pending" | "uploading" | "done" | "failed";
export interface FileUploadState {
  name: string;
  status: FileUploadStatus;
  percent: number;
  error?: string;
}
export type CreateOntologyPhase = "uploading" | "creating" | "done";
export interface CreateOntologyProgress {
  files: FileUploadState[];
  phase: CreateOntologyPhase;
}

export function useDocuments() {
  return useQuery({
    queryKey: ["documents"],
    queryFn: () => apiFetch<Document[]>("/documents"),
  });
}

export function useDocument(id: string | null | undefined) {
  return useQuery({
    queryKey: ["document", id],
    queryFn: () => apiFetch<Document>(`/documents/${id}`),
    enabled: !!id,
  });
}

export function useUploadDocuments() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (files: FileList) => {
      const form = new FormData();
      for (const file of files) {
        form.append("files", file);
      }
      return apiFetch<Document[]>("/documents/upload", {
        method: "POST",
        body: form,
      });
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: ["documents"] }),
  });
}

export function useDeleteDocument() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (id: string) =>
      apiFetch(`/documents/${id}`, { method: "DELETE" }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["documents"] }),
  });
}

export function useOntologies() {
  return useQuery({
    queryKey: ["ontologies"],
    queryFn: () => apiFetch<Ontology[]>("/ontologies"),
  });
}

export function useOntologyGroup(groupId: string) {
  return useQuery({
    queryKey: ["ontology-group", groupId],
    queryFn: () => apiFetch<Ontology[]>(`/ontologies/group/${groupId}`),
    refetchInterval: (query) => {
      const runs = query.state.data;
      if (!runs) return 2000;
      const anyPending = runs.some(
        (r) => r.status === "pending" || r.status === "generating"
      );
      return anyPending ? 2000 : false;
    },
  });
}

export function useOntology(id: string) {
  return useQuery({
    queryKey: ["ontology", id],
    queryFn: () => apiFetch<Ontology>(`/ontologies/${id}`),
    refetchInterval: (query) => {
      const status = query.state.data?.status;
      return status === "pending" || status === "generating" ? 2000 : false;
    },
  });
}

export function useCreateOntology() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (data: {
      name: string;
      useCase: string;
      files: File[];
      pipelines: string[];
      collibraSelections?: CollibraSelection[];
      onProgress?: (p: CreateOntologyProgress) => void;
    }) => {
      const states: FileUploadState[] = data.files.map((f) => ({
        name: f.name,
        status: "pending",
        percent: 0,
      }));
      const emit = (phase: CreateOntologyPhase) =>
        data.onProgress?.({ files: states.map((s) => ({ ...s })), phase });

      emit("uploading");

      const uploadedIds = new Array<string | undefined>(data.files.length);
      let firstError: unknown = null;
      let cursor = 0;

      const runWorker = async () => {
        while (true) {
          if (firstError) return;
          const i = cursor++;
          if (i >= data.files.length) return;
          states[i].status = "uploading";
          emit("uploading");
          try {
            const doc = await uploadFileWithProgress(data.files[i], (pct) => {
              states[i].percent = pct;
              emit("uploading");
            });
            states[i].status = "done";
            states[i].percent = 100;
            uploadedIds[i] = doc.id;
            emit("uploading");
          } catch (err) {
            states[i].status = "failed";
            states[i].error = err instanceof Error ? err.message : String(err);
            emit("uploading");
            if (!firstError) firstError = err;
          }
        }
      };

      if (data.files.length > 0) {
        const workerCount = Math.min(UPLOAD_CONCURRENCY, data.files.length);
        await Promise.all(Array.from({ length: workerCount }, runWorker));
        if (firstError) throw firstError;
      }

      const documentIds = uploadedIds.filter((id): id is string => !!id);
      const collibraSelections = data.collibraSelections ?? [];

      emit("creating");
      const created = await apiFetch<Ontology[]>("/ontologies", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          name: data.name,
          useCase: data.useCase,
          pipelines: data.pipelines,
          documentIds,
          collibraSelections,
        }),
      });
      emit("done");
      return created;
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: ["ontologies"] }),
  });
}

export interface CollibraUnavailable {
  reason: "not_configured" | "error";
  message: string;
}

async function fetchCollibraJson<T>(path: string): Promise<T> {
  const res = await fetch(`/api${path}`);
  if (!res.ok) {
    let payload: { error?: string; code?: string } = {};
    try {
      payload = await res.json();
    } catch {
      /* ignore */
    }
    if (res.status === 503 && payload.code === "not_configured") {
      const err = new Error(payload.error ?? "Collibra not configured") as Error & {
        reason: "not_configured";
      };
      err.reason = "not_configured";
      throw err;
    }
    throw new Error(payload.error ?? `API error ${res.status}`);
  }
  return (await res.json()) as T;
}

export function useCollibraGlossaries() {
  return useQuery({
    queryKey: ["collibra", "glossaries"],
    queryFn: () => fetchCollibraJson<CollibraGlossary[]>("/collibra/glossaries"),
    retry: false,
    staleTime: 60_000,
  });
}

export function useConfluencePageLookup(pageId: string | null) {
  return useQuery({
    queryKey: ["confluence", "page", pageId],
    queryFn: () =>
      fetchCollibraJson<ConfluencePageInfo>(`/confluence/pages/${pageId}`),
    enabled: !!pageId,
    retry: false,
    staleTime: 60_000,
  });
}

export function useConfluenceSearch(query: string) {
  const trimmed = query.trim();
  return useQuery({
    queryKey: ["confluence", "search", trimmed],
    queryFn: () =>
      fetchCollibraJson<ConfluenceSearchResult[]>(
        `/confluence/search?q=${encodeURIComponent(trimmed)}`
      ),
    enabled: trimmed.length >= 2,
    retry: false,
    staleTime: 30_000,
  });
}

export interface EnqueueSourcesResponse {
  sources: { sourceId: string; jobId: string }[];
}

export function useImportProjectConfluencePages(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (selections: ConfluenceSelection[]) =>
      apiFetch<EnqueueSourcesResponse>(`/projects/${projectId}/kb/confluence`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          selections: selections.map((s) => ({
            pageId: s.pageId,
            pageTitle: s.pageTitle,
            includeChildren: s.includeChildren,
          })),
        }),
      }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["project", projectId] });
    },
  });
}

export function useCollibraGlossaryAssets(domainId: string | null) {
  return useQuery({
    queryKey: ["collibra", "assets", domainId],
    queryFn: () =>
      fetchCollibraJson<{ items: CollibraAssetSummary[]; nextCursor: string | null }>(
        `/collibra/glossaries/${domainId}/assets?limit=500`
      ),
    enabled: !!domainId,
    retry: false,
    staleTime: 30_000,
  });
}

export function useCollibraDataProducts() {
  return useQuery({
    queryKey: ["collibra", "data-products"],
    queryFn: () =>
      fetchCollibraJson<CollibraDataProductDomain[]>("/collibra/data-products"),
    retry: false,
    staleTime: 60_000,
  });
}

export function useCollibraDataProductAssets(domainId: string | null) {
  return useQuery({
    queryKey: ["collibra", "data-product-assets", domainId],
    queryFn: () =>
      fetchCollibraJson<{ items: CollibraAssetSummary[]; nextCursor: string | null }>(
        `/collibra/data-products/${domainId}/assets?limit=500`
      ),
    enabled: !!domainId,
    retry: false,
    staleTime: 30_000,
  });
}

export function useImportCollibraToKb(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: ({
      source,
      selections,
    }: {
      source: CollibraKbKind;
      selections: CollibraKbSelection[];
    }) =>
      apiFetch<EnqueueSourcesResponse>(`/projects/${projectId}/kb/collibra`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ source, selections }),
      }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["project", projectId] });
    },
  });
}

// Polls while the job is in flight. Each tick invalidates the project detail
// so the source list row reflects the latest status+progress.
export function useSourceImportJob(jobId: string | null | undefined, projectId?: string) {
  const qc = useQueryClient();
  return useQuery({
    queryKey: ["source-job", jobId],
    queryFn: async () => {
      const job = await apiFetch<SourceImportJob>(`/source-jobs/${jobId}`);
      if (projectId) {
        qc.invalidateQueries({ queryKey: ["project", projectId] });
      }
      return job;
    },
    enabled: !!jobId,
    refetchInterval: (query) => {
      const s = query.state.data?.status;
      return s === "pending" || s === "running" ? 1500 : false;
    },
  });
}

export function useCancelSourceImportJob() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (jobId: string) =>
      apiFetch(`/source-jobs/${jobId}/cancel`, { method: "POST" }),
    onSuccess: (_, jobId) => {
      qc.invalidateQueries({ queryKey: ["source-job", jobId] });
    },
  });
}

export function useDeleteProjectSource(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (sourceId: string) =>
      apiFetch(`/projects/${projectId}/sources/${sourceId}`, { method: "DELETE" }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["project", projectId] }),
  });
}

export function useDeleteOntologyGroup() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (groupId: string) =>
      apiFetch(`/ontologies/group/${groupId}`, { method: "DELETE" }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["ontologies"] }),
  });
}

export function useDeleteOntology() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (id: string) =>
      apiFetch(`/ontologies/${id}`, { method: "DELETE" }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["ontologies"] }),
  });
}

export function useCancelOntology(groupId?: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (id: string) =>
      apiFetch(`/ontologies/${id}/cancel`, { method: "POST" }),
    onSuccess: (_, id) => {
      qc.invalidateQueries({ queryKey: ["ontology", id] });
      if (groupId) {
        qc.invalidateQueries({ queryKey: ["ontology-group", groupId] });
      }
    },
  });
}

export function useRelaunchOntology(groupId?: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (id: string) =>
      apiFetch(`/ontologies/${id}/relaunch`, { method: "POST" }),
    onSuccess: (_, id) => {
      qc.invalidateQueries({ queryKey: ["ontology", id] });
      if (groupId) {
        qc.invalidateQueries({ queryKey: ["ontology-group", groupId] });
      }
    },
  });
}

export function useOntologyProvenance(ontologyId: string | null | undefined) {
  return useQuery({
    queryKey: ["ontology-provenance", ontologyId],
    queryFn: () =>
      apiFetch<OntologyProvenance>(`/ontologies/${ontologyId}/provenance`),
    enabled: !!ontologyId,
  });
}

export function useOntologyHistory(ontologyId: string | null | undefined) {
  return useQuery({
    queryKey: ["ontology-history", ontologyId],
    queryFn: () =>
      apiFetch<AppliedChangeSet[]>(`/ontologies/${ontologyId}/history`),
    enabled: !!ontologyId,
  });
}

export function useCreateConversation() {
  return useMutation({
    mutationFn: (ontologyId: string) =>
      apiFetch<ConversationSnapshot>("/conversations", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ ontologyId }),
      }),
  });
}

export function useConversation(
  id: string | null | undefined,
  opts?: { poll?: boolean }
) {
  return useQuery({
    queryKey: ["conversation", id],
    queryFn: () => apiFetch<ConversationSnapshot>(`/conversations/${id}`),
    enabled: !!id,
    refetchInterval: opts?.poll ? 1200 : false,
  });
}

export function useSendMessage(conversationId: string | null | undefined) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (content: string) =>
      apiFetch<ConversationSnapshot>(
        `/conversations/${conversationId}/messages`,
        {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ content }),
        }
      ),
    onSuccess: (snap) =>
      qc.setQueryData(["conversation", conversationId], snap),
  });
}

export function useApproveProposal(
  conversationId: string | null | undefined,
  opts?: { ontologyId?: string; groupId?: string }
) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: () =>
      apiFetch<ConversationSnapshot>(
        `/conversations/${conversationId}/approve`,
        { method: "POST" }
      ),
    onSuccess: (snap) => {
      qc.setQueryData(["conversation", conversationId], snap);
      if (opts?.ontologyId) {
        qc.invalidateQueries({
          queryKey: ["ontology-history", opts.ontologyId],
        });
      }
      if (opts?.groupId) {
        qc.invalidateQueries({ queryKey: ["ontology-group", opts.groupId] });
      }
    },
  });
}

export function useRejectProposal(conversationId: string | null | undefined) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: () =>
      apiFetch<ConversationSnapshot>(
        `/conversations/${conversationId}/reject`,
        { method: "POST" }
      ),
    onSuccess: (snap) =>
      qc.setQueryData(["conversation", conversationId], snap),
  });
}

export function useCloseConversation() {
  return useMutation({
    mutationFn: (conversationId: string) =>
      apiFetch(`/conversations/${conversationId}/close`, { method: "POST" }),
  });
}

// ---------- Projects ----------

export function useProjects() {
  return useQuery({
    queryKey: ["projects"],
    queryFn: () => apiFetch<Project[]>("/projects"),
  });
}

export function useProject(id: string | null | undefined) {
  return useQuery({
    queryKey: ["project", id],
    queryFn: () => apiFetch<ProjectDetail>(`/projects/${id}`),
    enabled: !!id,
  });
}

export function useCreateProject() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (data: {
      name: string;
      description?: string | null;
      ontologyGroupId?: string | null;
    }) =>
      apiFetch<Project>("/projects", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(data),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["projects"] }),
  });
}

export function useUpdateProject(id: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (data: {
      name?: string;
      description?: string | null;
      ontologyGroupId?: string | null;
      mcpActive?: boolean;
      mcpInstructions?: string | null;
      adminMcpActive?: boolean;
      adminMcpInstructions?: string | null;
      enabledTools?: string[];
    }) =>
      apiFetch<Project>(`/projects/${id}`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(data),
      }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["projects"] });
      qc.invalidateQueries({ queryKey: ["project", id] });
      qc.invalidateQueries({ queryKey: ["project-mcp-tools", id] });
      qc.invalidateQueries({ queryKey: ["project-admin-mcp-tools", id] });
    },
  });
}

export function useSuggestMcpInstructions(projectId: string) {
  return useMutation({
    mutationFn: () =>
      apiFetch<{ instructions: string }>(
        `/projects/${projectId}/mcp-instructions/suggest`,
        { method: "POST" }
      ),
  });
}

export function useSuggestAdminMcpInstructions(projectId: string) {
  return useMutation({
    mutationFn: () =>
      apiFetch<{ instructions: string }>(
        `/projects/${projectId}/mcp-admin-instructions/suggest`,
        { method: "POST" }
      ),
  });
}

export function useAdminMcpTools(projectId: string) {
  return useQuery({
    queryKey: ["project-admin-mcp-tools", projectId],
    queryFn: () =>
      apiFetch<McpTool[]>(`/projects/${projectId}/mcp/admin-tools`),
  });
}

export function useDeleteProject() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (id: string) =>
      apiFetch(`/projects/${id}`, { method: "DELETE" }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["projects"] }),
  });
}

export function useUploadKbFiles(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (data: { files: File[]; folderPath?: string }) => {
      const form = new FormData();
      for (const f of data.files) form.append("files", f);
      if (data.folderPath) form.append("folderPath", data.folderPath);
      return apiFetch<ProjectKbItem[]>(`/projects/${projectId}/kb/upload`, {
        method: "POST",
        body: form,
      });
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: ["project", projectId] }),
  });
}

export function useDeleteKbItem(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (itemId: string) =>
      apiFetch(`/projects/${projectId}/kb/items/${itemId}`, { method: "DELETE" }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["project", projectId] }),
  });
}

export function useDeleteKbFolder(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (folderPath: string) =>
      apiFetch<{ ok: boolean; deletedItems: number }>(
        `/projects/${projectId}/kb/folder?path=${encodeURIComponent(folderPath)}`,
        { method: "DELETE" }
      ),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["project", projectId] }),
  });
}

export function useProjectSearch(projectId: string) {
  return useMutation({
    mutationFn: (data: { query: string; limit?: number }) =>
      apiFetch<ContextResult>(`/projects/${projectId}/search`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(data),
      }),
  });
}

export function useMcpTools(projectId: string) {
  return useQuery({
    queryKey: ["project-mcp-tools", projectId],
    queryFn: () => apiFetch<McpTool[]>(`/projects/${projectId}/mcp/tools`),
  });
}

// ---------- Facts (plain-English assertions) ----------

export function useFacts(projectId: string) {
  return useQuery({
    queryKey: ["facts", projectId],
    queryFn: () => apiFetch<Fact[]>(`/projects/${projectId}/facts`),
  });
}

export function useAddFact(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (data: { text: string; status?: FactStatus }) =>
      apiFetch<Fact>(`/projects/${projectId}/facts`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(data),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["facts", projectId] }),
  });
}

export function useUpdateFact(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (data: {
      factId: string;
      text?: string;
      status?: FactStatus;
    }) =>
      apiFetch<Fact>(`/projects/${projectId}/facts/${data.factId}`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ text: data.text, status: data.status }),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["facts", projectId] }),
  });
}

export function useDeleteFact(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (factId: string) =>
      apiFetch(`/projects/${projectId}/facts/${factId}`, {
        method: "DELETE",
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["facts", projectId] }),
  });
}

// ---------- Warnings (polymorphic: fact | document) ----------

export interface WarningFilters {
  targetType?: WarningTargetType;
  targetId?: string;
  level?: WarningLevel;
}

declare const __WARNINGS_FF__: boolean;

export function useWarnings(projectId: string, filters?: WarningFilters) {
  const params = new URLSearchParams();
  if (filters?.targetType) params.set("targetType", filters.targetType);
  if (filters?.targetId) params.set("targetId", filters.targetId);
  if (filters?.level) params.set("level", filters.level);
  const qs = params.toString();
  return useQuery({
    queryKey: [
      "warnings",
      projectId,
      filters?.targetType ?? "",
      filters?.targetId ?? "",
      filters?.level ?? "",
    ],
    queryFn: () =>
      apiFetch<ProjectWarning[]>(
        `/projects/${projectId}/warnings${qs ? `?${qs}` : ""}`
      ),
    enabled: __WARNINGS_FF__,
  });
}

export function useAddWarning(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (data: {
      targetType: WarningTargetType;
      targetId: string;
      level: WarningLevel;
      category: string;
      message: string;
      lineNumber?: number | null;
    }) =>
      apiFetch<ProjectWarning>(`/projects/${projectId}/warnings`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(data),
      }),
    onSuccess: () =>
      qc.invalidateQueries({ queryKey: ["warnings", projectId] }),
  });
}

export function useUpdateWarning(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (data: {
      warningId: string;
      level?: WarningLevel;
      category?: string;
      message?: string;
      lineNumber?: number | null;
    }) =>
      apiFetch<ProjectWarning>(
        `/projects/${projectId}/warnings/${data.warningId}`,
        {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            level: data.level,
            category: data.category,
            message: data.message,
            lineNumber: data.lineNumber,
          }),
        }
      ),
    onSuccess: () =>
      qc.invalidateQueries({ queryKey: ["warnings", projectId] }),
  });
}

export function useDeleteWarning(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (warningId: string) =>
      apiFetch(`/projects/${projectId}/warnings/${warningId}`, {
        method: "DELETE",
      }),
    onSuccess: () =>
      qc.invalidateQueries({ queryKey: ["warnings", projectId] }),
  });
}

// ---------- Skills ----------

export type SkillScope = "all" | "generic" | "project";

export function useSkills(filters?: {
  q?: string;
  scope?: SkillScope;
  projectId?: string | null;
}) {
  const params = new URLSearchParams();
  if (filters?.q) params.set("q", filters.q);
  if (filters?.scope && filters.scope !== "all") params.set("scope", filters.scope);
  if (filters?.projectId) params.set("projectId", filters.projectId);
  const qs = params.toString();
  return useQuery({
    queryKey: ["skills", filters?.q ?? "", filters?.scope ?? "all", filters?.projectId ?? ""],
    queryFn: () => apiFetch<SkillSummary[]>(`/skills${qs ? `?${qs}` : ""}`),
  });
}

export function useSkill(id: string | null | undefined) {
  return useQuery({
    queryKey: ["skill", id],
    queryFn: () => apiFetch<SkillDetail>(`/skills/${id}`),
    enabled: !!id,
  });
}

export function useSkillVersion(
  skillId: string | null | undefined,
  versionId: string | null | undefined
) {
  return useQuery({
    queryKey: ["skill-version", skillId, versionId],
    queryFn: () =>
      apiFetch<SkillVersionDetail>(`/skills/${skillId}/versions/${versionId}`),
    enabled: !!skillId && !!versionId,
  });
}

export function useSkillFile(
  skillId: string | null | undefined,
  versionId: string | null | undefined,
  path: string | null
) {
  return useQuery({
    queryKey: ["skill-file", skillId, versionId, path],
    queryFn: () =>
      apiFetch<SkillFileContent>(
        `/skills/${skillId}/versions/${versionId}/files/${path}`
      ),
    enabled: !!skillId && !!versionId && !!path,
  });
}

export function useCreateSkill() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (data: {
      name?: string;
      displayName: string;
      description: string;
      projectId?: string | null;
      version?: string;
    }) =>
      apiFetch<SkillSummary & { currentVersionId: string }>("/skills", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(data),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["skills"] }),
  });
}

export function useUpdateSkill(id: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (data: {
      displayName?: string;
      description?: string;
      projectId?: string | null;
    }) =>
      apiFetch<SkillSummary>(`/skills/${id}`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(data),
      }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["skill", id] });
      qc.invalidateQueries({ queryKey: ["skills"] });
    },
  });
}

export function useDeleteSkill() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (id: string) => apiFetch(`/skills/${id}`, { method: "DELETE" }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["skills"] }),
  });
}

export function useCreateSkillVersion(skillId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (data: { version: string; sourceVersionId?: string }) =>
      apiFetch(`/skills/${skillId}/versions`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(data),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["skill", skillId] }),
  });
}

export function useUpdateSkillVersion(skillId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (data: { versionId: string; status?: SkillStatus; version?: string }) =>
      apiFetch(`/skills/${skillId}/versions/${data.versionId}`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ status: data.status, version: data.version }),
      }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["skill", skillId] });
      qc.invalidateQueries({ queryKey: ["skill-version", skillId] });
      qc.invalidateQueries({ queryKey: ["skills"] });
    },
  });
}

export function useWriteSkillFile(skillId: string, versionId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (data: { path: string; content: string; mimeType?: string }) =>
      apiFetch(`/skills/${skillId}/versions/${versionId}/files/${data.path}`, {
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ content: data.content, mimeType: data.mimeType }),
      }),
    onSuccess: (_, vars) => {
      qc.invalidateQueries({ queryKey: ["skill-version", skillId, versionId] });
      qc.invalidateQueries({ queryKey: ["skill-file", skillId, versionId, vars.path] });
      qc.invalidateQueries({ queryKey: ["skill", skillId] });
    },
  });
}

export function useDeleteSkillFile(skillId: string, versionId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (path: string) =>
      apiFetch(`/skills/${skillId}/versions/${versionId}/files/${path}`, {
        method: "DELETE",
      }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["skill-version", skillId, versionId] });
    },
  });
}

export function useUploadSkillFiles(skillId: string, versionId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (data: {
      files: File[];
      paths?: string[];
      folderPath?: string;
    }) => {
      const form = new FormData();
      for (const f of data.files) form.append("files", f);
      if (data.paths) for (const p of data.paths) form.append("paths", p);
      if (data.folderPath) form.append("folderPath", data.folderPath);
      return apiFetch(`/skills/${skillId}/versions/${versionId}/upload`, {
        method: "POST",
        body: form,
      });
    },
    onSuccess: () =>
      qc.invalidateQueries({ queryKey: ["skill-version", skillId, versionId] }),
  });
}

async function marketplaceFetch<T>(init?: RequestInit): Promise<T> {
  const res = await fetch("/marketplace/settings", init);
  if (!res.ok) throw new Error(`Marketplace error ${res.status}: ${await res.text()}`);
  return res.json() as Promise<T>;
}

export function useMarketplaceSettings() {
  return useQuery({
    queryKey: ["marketplace-settings"],
    queryFn: () => marketplaceFetch<MarketplaceSettings>(),
  });
}

export function useUpdateMarketplaceSettings() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (data: Partial<Omit<MarketplaceSettings, "id" | "updatedAt" | "marketplaceUrl">>) =>
      marketplaceFetch<MarketplaceSettings>({
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(data),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["marketplace-settings"] }),
  });
}

export function useIntegrationCredentials() {
  return useQuery({
    queryKey: ["settings", "integrations"],
    queryFn: () =>
      apiFetch<IntegrationsStatusMap>("/settings/integrations"),
    staleTime: 10_000,
  });
}

export function useSaveIntegrationCredentials(provider: IntegrationProvider) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (vars: {
      config: IntegrationConfigInput | null;
      markVerified?: boolean;
    }) =>
      apiFetch<IntegrationStatus>(`/settings/integrations/${provider}`, {
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          config: vars.config,
          markVerified: vars.markVerified === true,
        }),
      }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["settings", "integrations"] });
    },
  });
}

// Ephemeral test: probes the provided overrides (merged with stored creds on
// the server) without persisting anything.
export function useTestIntegrationCredentials(provider: IntegrationProvider) {
  return useMutation({
    mutationFn: (overrides: IntegrationConfigInput | null) =>
      apiFetch<{ ok: boolean; error?: string }>(
        `/settings/integrations/${provider}/test`,
        {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(overrides ?? {}),
        }
      ),
  });
}

export function useMcpLogs(projectId: string) {
  return useQuery({
    queryKey: ["project-mcp-logs", projectId],
    queryFn: () => apiFetch<McpCallLog[]>(`/projects/${projectId}/mcp/logs`),
    refetchInterval: 5000,
  });
}

export function useKbVersions(projectId: string) {
  return useQuery({
    queryKey: ["project-kb-versions", projectId],
    queryFn: () =>
      apiFetch<KbVersionsResponse>(`/projects/${projectId}/kb/versions`),
    refetchInterval: 5000,
  });
}

export function usePublishKbVersion(projectId: string) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (versionId: string) =>
      apiFetch(`/projects/${projectId}/kb/versions/${versionId}/publish`, {
        method: "POST",
      }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["project-kb-versions", projectId] });
      qc.invalidateQueries({ queryKey: ["project", projectId] });
    },
  });
}
