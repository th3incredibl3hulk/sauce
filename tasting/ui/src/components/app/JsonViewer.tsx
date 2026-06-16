import { useState } from "react"
import { ChevronRight, ChevronDown } from "lucide-react"
import { cn } from "@/lib/utils"

interface Props {
  data: unknown
  depth?: number
  defaultExpanded?: boolean
}

function JsonNode({ data, depth = 0, defaultExpanded = true }: Props) {
  const [open, setOpen] = useState(defaultExpanded && depth < 2)

  if (data === null) return <span className="text-muted-foreground">null</span>
  if (data === undefined) return <span className="text-muted-foreground">undefined</span>
  if (typeof data === "boolean") return <span className="text-primary">{String(data)}</span>
  if (typeof data === "number") return <span className="text-info">{data}</span>
  if (typeof data === "string") {
    if (data.length > 200) {
      return (
        <span className="text-success whitespace-pre-wrap break-all">
          "{data.slice(0, 200)}…"
        </span>
      )
    }
    return <span className="text-success">"{data}"</span>
  }

  if (Array.isArray(data)) {
    if (data.length === 0) return <span className="text-muted-foreground">[]</span>
    return (
      <span>
        <button
          onClick={() => setOpen((v) => !v)}
          className="inline-flex items-center hover:text-foreground text-muted-foreground"
        >
          {open ? <ChevronDown className="size-3" /> : <ChevronRight className="size-3" />}
          <span className="ml-0.5">[{data.length}]</span>
        </button>
        {open && (
          <div className="ml-4 border-l border-border/50 pl-2">
            {data.map((v, i) => (
              <div key={i} className="flex gap-1">
                <span className="text-muted-foreground text-xs mt-0.5">{i}</span>
                <JsonNode data={v} depth={depth + 1} defaultExpanded={depth < 1} />
              </div>
            ))}
          </div>
        )}
      </span>
    )
  }

  if (typeof data === "object") {
    const entries = Object.entries(data as Record<string, unknown>)
    if (entries.length === 0) return <span className="text-muted-foreground">{"{}"}</span>
    return (
      <span>
        <button
          onClick={() => setOpen((v) => !v)}
          className="inline-flex items-center hover:text-foreground text-muted-foreground"
        >
          {open ? <ChevronDown className="size-3" /> : <ChevronRight className="size-3" />}
          <span className="ml-0.5">{"{"}…{"}"}</span>
        </button>
        {open && (
          <div className="ml-4 border-l border-border/50 pl-2">
            {entries.map(([k, v]) => (
              <div key={k} className="flex gap-1.5 items-start">
                <span className="text-foreground/70 shrink-0">{k}:</span>
                <JsonNode data={v} depth={depth + 1} defaultExpanded={depth < 1} />
              </div>
            ))}
          </div>
        )}
      </span>
    )
  }

  return <span>{String(data)}</span>
}

export function JsonViewer({ data, className }: { data: unknown; className?: string }) {
  return (
    <div className={cn("font-mono text-xs leading-relaxed", className)}>
      <JsonNode data={data} depth={0} defaultExpanded />
    </div>
  )
}
