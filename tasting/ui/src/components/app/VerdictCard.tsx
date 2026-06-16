import { CheckCircle, XCircle } from "lucide-react"
import { cn } from "@/lib/utils"
import { fmtCost, fmtMs } from "@/lib/format"
import type { VerdictOut } from "@/api/types"

interface Props {
  verdict: VerdictOut
  fresh?: boolean
  onClick?: () => void
}

export function VerdictCard({ verdict, fresh, onClick }: Props) {
  const accuracy =
    verdict.scores.exec_accuracy ??
    verdict.scores.exact_match ??
    verdict.scores.judge_correct

  return (
    <button
      onClick={onClick}
      className={cn(
        "w-full text-left border px-4 py-3",
        "flex items-start justify-between gap-4",
        "hover:bg-accent/30 transition-colors",
        fresh && "verdict-pulse",
        verdict.correct
          ? "border-success/20 bg-success/5"
          : "border-destructive/15 bg-destructive/5"
      )}
    >
      <div className="min-w-0 flex-1">
        <div className="flex items-center gap-2">
          {verdict.correct ? (
            <CheckCircle className="size-4 shrink-0 text-success" />
          ) : (
            <XCircle className="size-4 shrink-0 text-destructive" />
          )}
          <span className="font-mono text-sm truncate">{verdict.task_id}</span>
          {verdict.error_type && (
            <span className="text-xs px-1.5 py-0.5 rounded bg-destructive/10 text-destructive shrink-0">
              {verdict.error_type}
            </span>
          )}
        </div>

        {verdict.answer && (
          <p className="mt-1 text-xs text-muted-foreground line-clamp-1 pl-6">
            {verdict.answer}
          </p>
        )}
      </div>

      <div className="flex gap-3 text-xs text-muted-foreground shrink-0 font-mono tabular-nums">
        {accuracy !== undefined && (
          <span className={cn(accuracy === 1 ? "text-success" : accuracy === 0 ? "text-destructive" : "")}>
            {(accuracy * 100).toFixed(0)}%
          </span>
        )}
        <span>{verdict.turns}t</span>
        <span>{fmtCost(verdict.cost_usd)}</span>
        <span>{fmtMs(verdict.ms)}</span>
      </div>
    </button>
  )
}
