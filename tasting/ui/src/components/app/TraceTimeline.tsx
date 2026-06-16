import { useState } from "react"
import {
  Zap, ArrowLeft, MessageSquare, User, Flag, Activity
} from "lucide-react"
import { cn } from "@/lib/utils"
import { fmtTokens } from "@/lib/format"
import { JsonViewer } from "./JsonViewer"
import type { TraceEvent } from "@/api/types"

const KIND_CONFIG = {
  tool_call:   { icon: Zap,           cls: "bg-primary/10 text-primary", label: "Tool call" },
  tool_result: { icon: ArrowLeft,     cls: "bg-success/10 text-success",  label: "Tool result" },
  assistant:   { icon: MessageSquare, cls: "bg-info/10 text-info",        label: "Assistant" },
  user:        { icon: User,          cls: "bg-muted text-muted-foreground", label: "User" },
  result:      { icon: Flag,          cls: "bg-primary/10 text-primary",  label: "Result" },
  progress:    { icon: Activity,      cls: "bg-warning/10 text-warning-foreground", label: "Progress" },
}

interface Props {
  events: TraceEvent[]
  className?: string
}

export function TraceTimeline({ events, className }: Props) {
  const [selected, setSelected] = useState<number | null>(null)

  if (events.length === 0) {
    return <p className="text-muted-foreground text-sm">No trace events.</p>
  }

  const sel = selected !== null ? events[selected] : null

  return (
    <div className={cn("flex gap-4 min-h-0", className)}>
      {/* Timeline */}
      <div className="w-72 shrink-0 overflow-y-auto">
        <div className="flex flex-col">
          {events.map((ev, i) => {
            const cfg = KIND_CONFIG[ev.kind] ?? KIND_CONFIG.tool_call
            const Icon = cfg.icon
            const isSelected = selected === i

            return (
              <button
                key={i}
                onClick={() => setSelected(isSelected ? null : i)}
                className={cn(
                  "flex items-start gap-2.5 px-3 py-2 text-left",
                  "border-b border-border/50 last:border-0",
                  "hover:bg-accent/40 transition-colors",
                  isSelected && "bg-accent/60 border-l-2 border-l-primary"
                )}
              >
                <span className={cn("mt-0.5 rounded p-1 shrink-0", cfg.cls)}>
                  <Icon className="size-3" />
                </span>
                <div className="min-w-0 flex-1">
                  <div className="flex items-baseline gap-1.5">
                    <span className="text-xs font-medium truncate">
                      {ev.tool ?? ev.kind}
                    </span>
                    {ev.kind === "progress" && ev.percent !== undefined && (
                      <span className="text-xs text-muted-foreground">{ev.percent}%</span>
                    )}
                  </div>
                  <div className="flex gap-2 mt-0.5 font-mono text-xs text-muted-foreground">
                    {(ev.tokens_in || ev.tokens_out) && (
                      <span>↑{fmtTokens(ev.tokens_in)} ↓{fmtTokens(ev.tokens_out)}</span>
                    )}
                  </div>
                </div>
              </button>
            )
          })}
        </div>
      </div>

      {/* Detail pane */}
      <div className="flex-1 overflow-y-auto border border-border bg-muted/30 p-4">
        {sel ? (
          <div className="flex flex-col gap-4">
            <div className="flex items-center gap-2">
              <span className="text-sm font-medium">{sel.tool ?? sel.kind}</span>
              {sel.kind === "progress" && sel.message && (
                <span className="text-sm text-muted-foreground">{sel.message}</span>
              )}
            </div>

            {sel.input !== undefined && (
              <div>
                <p className="text-xs font-medium text-muted-foreground uppercase tracking-wide mb-1.5">
                  Input
                </p>
                <div className="rounded border border-border bg-background p-3">
                  <JsonViewer data={sel.input} />
                </div>
              </div>
            )}

            {sel.output !== undefined && (
              <div>
                <p className="text-xs font-medium text-muted-foreground uppercase tracking-wide mb-1.5">
                  Output
                </p>
                <div className="rounded border border-border bg-background p-3">
                  <JsonViewer data={sel.output} />
                </div>
              </div>
            )}

            {sel.retrieved_ids && sel.retrieved_ids.length > 0 && (
              <div>
                <p className="text-xs font-medium text-muted-foreground uppercase tracking-wide mb-1.5">
                  Retrieved IDs
                </p>
                <div className="flex flex-wrap gap-1">
                  {sel.retrieved_ids.map((id) => (
                    <span key={id} className="font-mono text-xs px-1.5 py-0.5 rounded bg-primary/10 text-primary">
                      {id}
                    </span>
                  ))}
                </div>
              </div>
            )}
          </div>
        ) : (
          <p className="text-muted-foreground text-sm">
            Select an event to inspect its input/output.
          </p>
        )}
      </div>
    </div>
  )
}
