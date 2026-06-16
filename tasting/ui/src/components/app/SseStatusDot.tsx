import { cn } from "@/lib/utils"
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip"
import type { SseStatus } from "@/api/sse"

interface Props {
  status: SseStatus
  className?: string
}

const LABELS: Record<SseStatus, string> = {
  open: "Live — streaming verdicts",
  reconnecting: "Reconnecting…",
  closed: "Disconnected",
}

export function SseStatusDot({ status, className }: Props) {
  return (
    <Tooltip>
      <TooltipTrigger asChild>
        <div className={cn("flex items-center gap-1.5 cursor-default", className)}>
          <span
            className={cn(
              "size-1.5 rounded-full",
              status === "open"         && "bg-success animate-pulse",
              status === "reconnecting" && "bg-warning animate-pulse",
              status === "closed"       && "bg-muted-foreground/50"
            )}
          />
          <span className="text-xs text-muted-foreground">{LABELS[status]}</span>
        </div>
      </TooltipTrigger>
      <TooltipContent>SSE connection: {status}</TooltipContent>
    </Tooltip>
  )
}
