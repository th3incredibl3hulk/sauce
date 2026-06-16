import { useQuery, useMutation, useQueryClient, useInfiniteQuery } from "@tanstack/react-query"
import type {
  RunOut, VerdictPage, LeaderboardResponse, CompareOut,
  DatasetOut, CellOut, RunCreateIn, RunCreateOut, HealthOut, TraceOut, TraceEvent,
} from "./types"

const BASE = ""

async function api<T>(path: string, init?: RequestInit): Promise<T> {
  const res = await fetch(BASE + path, {
    headers: { "Content-Type": "application/json", ...init?.headers },
    ...init,
  })
  if (!res.ok) {
    const body = await res.json().catch(() => null)
    throw new Error(body?.error?.message ?? `HTTP ${res.status} ${res.statusText}`)
  }
  return res.json() as Promise<T>
}

// Health
export function useHealth() {
  return useQuery({
    queryKey: ["health"],
    queryFn: () => api<HealthOut>("/healthz"),
    refetchInterval: 30_000,
    retry: false,
  })
}

// Datasets
export function useDatasets() {
  return useQuery({
    queryKey: ["datasets"],
    queryFn: () => api<{ datasets: DatasetOut[] }>("/v1/datasets").then((r) => r.datasets),
  })
}

export function useDataset(id: string) {
  return useQuery({
    queryKey: ["dataset", id],
    queryFn: () => api<DatasetOut>(`/v1/datasets/${id}`),
    enabled: !!id,
  })
}

// Cells
export function useCells(params?: { dataset?: string; mode?: string }) {
  const qs = new URLSearchParams()
  if (params?.dataset) qs.set("dataset", params.dataset)
  if (params?.mode) qs.set("mode", params.mode)
  return useQuery({
    queryKey: ["cells", params],
    queryFn: () => api<{ cells: CellOut[] }>(`/v1/cells?${qs}`).then((r) => r.cells),
  })
}

export function useCell(id: string) {
  return useQuery({
    queryKey: ["cell", id],
    queryFn: () => api<CellOut>(`/v1/cells/${id}`),
    enabled: !!id,
  })
}

export function useCreateCell() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (body: unknown) =>
      api<CellOut>("/v1/cells", { method: "POST", body: JSON.stringify(body) }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["cells"] }),
  })
}

// Runs
export function useRuns(params?: { cell_id?: string; state?: string; dataset?: string }) {
  const qs = new URLSearchParams()
  if (params?.cell_id) qs.set("cell_id", params.cell_id)
  if (params?.state) qs.set("state", params.state)
  if (params?.dataset) qs.set("dataset", params.dataset)
  return useQuery({
    queryKey: ["runs", params],
    queryFn: () => api<{ runs: RunOut[] }>(`/v1/runs?${qs}`).then((r) => r.runs),
    refetchInterval: 5_000,
  })
}

const TERMINAL = new Set(["done", "failed", "cancelled"])

export function useRun(id: string) {
  return useQuery({
    queryKey: ["run", id],
    queryFn: () => api<RunOut>(`/v1/runs/${id}`),
    enabled: !!id,
    refetchInterval: (q) => {
      const state = q.state.data?.state
      return !state || TERMINAL.has(state) ? false : 5_000
    },
  })
}

export function useCreateRun() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (body: RunCreateIn) =>
      api<RunCreateOut>("/v1/runs", { method: "POST", body: JSON.stringify(body) }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["runs"] }),
  })
}

export function useCancelRun() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) => api<void>(`/v1/runs/${id}`, { method: "DELETE" }),
    onSuccess: (_d, id) => {
      qc.invalidateQueries({ queryKey: ["run", id] })
      qc.invalidateQueries({ queryKey: ["runs"] })
    },
  })
}

// Verdicts
interface VerdictsFilters {
  runId: string
  correct?: boolean
  error_type?: string
  limit?: number
}

export function useVerdicts(filters: VerdictsFilters) {
  const { runId, correct, error_type, limit = 50 } = filters
  return useInfiniteQuery({
    queryKey: ["verdicts", runId, correct, error_type],
    queryFn: ({ pageParam }) => {
      const qs = new URLSearchParams({ limit: String(limit) })
      if (correct !== undefined) qs.set("correct", String(correct))
      if (error_type) qs.set("error_type", error_type)
      if (pageParam) qs.set("cursor", pageParam as string)
      return api<VerdictPage>(`/v1/runs/${runId}/verdicts?${qs}`)
    },
    initialPageParam: null as string | null,
    getNextPageParam: (last) => last.page.has_more ? (last.page.next_cursor ?? undefined) : undefined,
    enabled: !!runId,
  })
}

// Traces
export function useTrace(runId: string, taskId: string) {
  return useQuery({
    queryKey: ["trace", runId, taskId],
    queryFn: () =>
      api<TraceOut>(`/v1/runs/${runId}/traces/${taskId}`).then(
        (r): TraceEvent[] => r.events ?? [],
      ),
    enabled: !!runId && !!taskId,
    retry: (n, err) => {
      if ((err as Error).message.startsWith("HTTP 413")) return false
      return n < 2
    },
  })
}

// Leaderboard
interface LeaderboardFilters {
  dataset?: string
  mode?: string
  engine?: string
  official?: boolean
}

export function useLeaderboard(filters: LeaderboardFilters = {}) {
  const qs = new URLSearchParams()
  if (filters.dataset) qs.set("dataset", filters.dataset)
  if (filters.mode) qs.set("mode", filters.mode)
  if (filters.engine) qs.set("engine", filters.engine)
  if (filters.official) qs.set("official", "true")
  return useQuery({
    queryKey: ["leaderboard", filters],
    queryFn: () => api<LeaderboardResponse>(`/v1/leaderboard?${qs}`).then((r) => r.rows),
    refetchInterval: 15_000,
  })
}

// Compare
export function useCompare(runA: string, runB: string) {
  return useQuery({
    queryKey: ["compare", runA, runB],
    queryFn: () => api<CompareOut>(`/v1/runs/${runA}/compare/${runB}`),
    enabled: !!runA && !!runB,
  })
}
