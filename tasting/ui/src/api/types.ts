// Hand-crafted types mirroring tasting/service/models/*.py and ui_handoff.md.
// Run `pnpm gen:api` when the service is up to regenerate from the live OpenAPI spec.

export type RunState =
  | "pending"
  | "setting_up"
  | "running"
  | "finalizing"
  | "done"
  | "failed"
  | "cancelled"

export interface RunProgress {
  stage: string
  percent: number | null
  message: string | null
  tasks_done: number | null
  tasks_total: number | null
}

export interface RunTotals {
  n: number
  correct: number
  cost_usd: number
}

export interface RunLinks {
  status: string
  verdicts: string
  events: string
}

export interface RunError {
  kind: string
  code?: number
  tail?: string
}

export interface RunOut {
  run_id: string
  state: RunState
  cell_id: string
  dataset: string
  slice: string | null
  official: boolean
  started: string
  finished: string | null
  config_hash: string
  corpus_hash: string
  progress: RunProgress | null
  totals: RunTotals | null
  error: RunError | null
  links: RunLinks
}

export interface VerdictOut {
  task_id: string
  cell_id: string
  run_id: string
  mode: string
  correct: boolean
  completed: boolean
  retrieval_sufficient: boolean | null
  error_type: string | null
  answer: string | null
  scores: Record<string, number>
  cost_usd: number
  turns: number
  ms: number
}

export interface PageInfo {
  next_cursor: string | null
  has_more: boolean
}

export interface VerdictPage {
  verdicts: VerdictOut[]
  page: PageInfo
}

export interface StratifiedBucket {
  accuracy: number
  n: number
  ci_low: number | null
  ci_high: number | null
}

export interface StratifiedBreakdown {
  by_difficulty: Record<string, StratifiedBucket>
  by_db_id: Record<string, StratifiedBucket>
}

export interface LeaderboardRow {
  run_id: string
  cell_id: string
  config_hash: string
  corpus_hash: string
  dataset: string
  mode: string
  engine: string | null
  official: boolean
  started: string
  finished: string | null
  totals: Record<string, number>
  stratified: StratifiedBreakdown | null
}

export interface LeaderboardResponse {
  rows: LeaderboardRow[]
  page: PageInfo
}

export interface ConfigDiffField {
  field: string
  a_value: string
  b_value: string
  affects_comparability: boolean
}

export interface StratifiedDiffBucket {
  a_accuracy: number
  b_accuracy: number
  delta: number
  a_n: number
  b_n: number
}

export interface CompareOut {
  run_id_a: string
  run_id_b: string
  directly_comparable: boolean
  warnings: string[]
  config_diff: ConfigDiffField[]
  stratified_diff: {
    by_difficulty: Record<string, StratifiedDiffBucket>
    by_db_id: Record<string, StratifiedDiffBucket>
  }
  per_task_diff: {
    a_correct_b_wrong: string[]
    b_correct_a_wrong: string[]
    both_correct: string[]
    both_wrong: string[]
    only_in_a: string[]
    only_in_b: string[]
  }
}

export interface DatasetOut {
  id: string
  version: string
  corpus_kind: string | null
  tasks_count: number | null
  holdout_count: number | null
}

export interface PreflightGate {
  name: string
  ok: boolean
  message: string | null
}

export interface CellOut {
  cell_id: string
  schema_version: number
  dataset: string
  mode: string
  engine_id: string | null
  dry_run_config_hash: string
  hash_is_provisional: boolean
  preflight: PreflightGate[]
  yaml_repr: string | null
}

export interface TraceEvent {
  ts: number
  kind: "tool_call" | "tool_result" | "assistant" | "user" | "result" | "progress"
  tool?: string
  input?: unknown
  output?: unknown
  retrieved_ids?: string[]
  tokens_in?: number
  tokens_out?: number
  stage?: string
  percent?: number
  message?: string
}

export interface RunCreateIn {
  cell_id: string
  slice?: string | null
  limit?: number | null
  official?: boolean
}

export interface RunCreateOut {
  run_id: string
}

export interface TraceOut {
  run_id: string
  task_id: string
  events: TraceEvent[]
}

export interface HealthOut {
  status: "ok" | "degraded"
  version?: string
}
