import type { WizardState } from "../store/wizard"

// Mirrors service/cell_builder.py build_cell() structured shape
export interface CellBuildRequest {
  engine: {
    id?: string
    mcp: {
      url?: string
      command?: string[]
      args?: string[]
      headers?: Record<string, string>
    }
  }
  dataset: string
  mode: "retrieval-only" | "agentic"
  slice?: string
  limit?: number
  evaluators?: string[]
}

export function wizardToCellRequest(state: WizardState): CellBuildRequest {
  const mcp: CellBuildRequest["engine"]["mcp"] = {}

  if (state.engineType === "http") {
    mcp.url = state.engineUrl
    if (Object.keys(state.engineHeaders).length > 0) {
      mcp.headers = state.engineHeaders
    }
  } else {
    mcp.command = state.engineCommand.trim().split(/\s+/).filter(Boolean)
    if (state.engineArgs.length > 0) {
      mcp.args = state.engineArgs
    }
  }

  const req: CellBuildRequest = {
    engine: {
      id: state.engineId || undefined,
      mcp,
    },
    dataset: state.dataset,
    mode: state.mode,
  }

  if (state.slice) req.slice = state.slice
  if (state.limit) req.limit = state.limit
  if (state.evaluators?.length) req.evaluators = state.evaluators

  return req
}

// Extract the evaluators list from a cell's yaml_repr string
export function extractEvaluatorsFromYaml(yamlText: string): string[] {
  const match = yamlText.match(/\bevaluators:\s*\n((?:[ \t]*-[ \t]*.+\n)*)/)
  if (!match) return []
  return match[1]
    .split("\n")
    .map((l) => l.replace(/^[ \t]*-[ \t]*/, "").trim())
    .filter(Boolean)
}

// Simple YAML serialiser for preview display (not for submission)
export function toYaml(obj: unknown, indent = 0): string {
  const pad = "  ".repeat(indent)
  if (obj === null || obj === undefined) return "null"
  if (typeof obj === "boolean") return String(obj)
  if (typeof obj === "number") return String(obj)
  if (typeof obj === "string") {
    if (obj.includes("\n") || obj.includes(":") || obj.includes("#")) {
      return `"${obj.replace(/"/g, '\\"')}"`
    }
    return obj
  }
  if (Array.isArray(obj)) {
    if (obj.length === 0) return "[]"
    return obj.map((v) => `\n${pad}- ${toYaml(v, indent + 1)}`).join("")
  }
  if (typeof obj === "object") {
    const entries = Object.entries(obj as Record<string, unknown>).filter(
      ([, v]) => v !== undefined && v !== null
    )
    if (entries.length === 0) return "{}"
    return entries
      .map(([k, v]) => {
        const val = toYaml(v, indent + 1)
        if (typeof v === "object" && v !== null && !Array.isArray(v)) {
          return `\n${pad}${k}:${val}`
        }
        if (Array.isArray(v) && (v as unknown[]).length > 0) {
          return `\n${pad}${k}:${val}`
        }
        return `\n${pad}${k}: ${val}`
      })
      .join("")
  }
  return String(obj)
}
