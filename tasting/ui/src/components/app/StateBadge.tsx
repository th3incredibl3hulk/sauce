import { cn } from "@/lib/utils"
import type { RunState } from "@/api/types"

const STATE_CONFIG: Record<RunState, { label: string; cls: string; dot: string }> = {
  pending:     { label: "Pending",     cls: "bg-muted text-muted-foreground",          dot: "bg-muted-foreground/50" },
  setting_up:  { label: "Setting up",  cls: "bg-warning/15 text-warning-foreground",   dot: "bg-yellow-400 animate-pulse" },
  running:     { label: "Running",     cls: "bg-info/15 text-info-foreground",         dot: "bg-blue-500 animate-pulse" },
  finalizing:  { label: "Finalizing",  cls: "bg-info/15 text-info-foreground",         dot: "bg-blue-400 animate-pulse" },
  done:        { label: "Done",        cls: "bg-success/15 text-success-foreground",   dot: "bg-success" },
  failed:      { label: "Failed",      cls: "bg-destructive/15 text-destructive",      dot: "bg-destructive" },
  cancelled:   { label: "Cancelled",   cls: "bg-muted text-muted-foreground",          dot: "bg-muted-foreground/50" },
}

interface Props {
  state: RunState
  className?: string
  size?: "sm" | "md"
}

export function StateBadge({ state, className, size = "md" }: Props) {
  const c = STATE_CONFIG[state] ?? STATE_CONFIG.pending
  return (
    <span
      className={cn(
        "inline-flex items-center gap-1.5 rounded-full font-medium",
        size === "sm" ? "px-2 py-0.5 text-xs" : "px-2.5 py-1 text-sm",
        c.cls,
        className
      )}
    >
      <span className={cn("size-1.5 rounded-full shrink-0", c.dot)} />
      {c.label}
    </span>
  )
}
