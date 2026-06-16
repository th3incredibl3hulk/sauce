import { CheckCircle, XCircle, AlertCircle, Loader } from "lucide-react"
import { cn } from "@/lib/utils"
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip"
import type { PreflightGate } from "@/api/types"

interface Props {
  gates: PreflightGate[]
  loading?: boolean
}

export function PreflightGates({ gates, loading }: Props) {
  if (loading) {
    return (
      <div className="flex items-center gap-2 text-muted-foreground text-sm">
        <Loader className="size-3.5 animate-spin" />
        Running preflight checks…
      </div>
    )
  }

  if (gates.length === 0) return null

  return (
    <div className="flex flex-wrap gap-3">
      {gates.map((gate) => (
        <Tooltip key={gate.name}>
          <TooltipTrigger asChild>
            <div
              className={cn(
                "flex items-center gap-1.5 text-sm px-2 py-1",
                gate.ok
                  ? "text-success bg-success/10"
                  : "text-destructive bg-destructive/10"
              )}
            >
              {gate.ok ? (
                <CheckCircle className="size-3.5" />
              ) : gate.message?.toLowerCase().includes("warn") ? (
                <AlertCircle className="size-3.5 text-warning" />
              ) : (
                <XCircle className="size-3.5" />
              )}
              <span className="font-medium capitalize">{gate.name.replace(/_/g, " ")}</span>
            </div>
          </TooltipTrigger>
          {gate.message && (
            <TooltipContent side="bottom" className="max-w-xs text-xs">
              {gate.message}
            </TooltipContent>
          )}
        </Tooltip>
      ))}
    </div>
  )
}
