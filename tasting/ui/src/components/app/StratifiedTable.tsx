import { cn } from "@/lib/utils"
import { fmtPct } from "@/lib/format"
import type { StratifiedBreakdown } from "@/api/types"

interface Props {
  data: StratifiedBreakdown
  className?: string
}

function CiBar({ accuracy, ciLow, ciHigh }: { accuracy: number; ciLow: number | null; ciHigh: number | null }) {
  return (
    <div className="flex items-center gap-2">
      <div className="relative h-1.5 w-24 bg-muted rounded-full overflow-visible">
        {ciLow !== null && ciHigh !== null && (
          <div
            className="absolute top-0 h-full bg-primary/20 rounded-full"
            style={{ left: `${ciLow * 100}%`, right: `${(1 - ciHigh) * 100}%` }}
          />
        )}
        <div
          className="absolute top-1/2 -translate-y-1/2 size-2.5 rounded-full bg-primary border-2 border-background"
          style={{ left: `${accuracy * 100}%`, transform: "translate(-50%, -50%)" }}
        />
      </div>
      <span className="font-mono text-xs tabular-nums text-foreground/80">{fmtPct(accuracy)}</span>
      {ciLow !== null && ciHigh !== null && (
        <span className="text-xs text-muted-foreground font-mono">
          [{fmtPct(ciLow)}–{fmtPct(ciHigh)}]
        </span>
      )}
    </div>
  )
}

function SubTable({ title, rows }: { title: string; rows: Record<string, { accuracy: number; n: number; ci_low: number | null; ci_high: number | null }> }) {
  const entries = Object.entries(rows)
  if (entries.length === 0) return null

  return (
    <div>
      <p className="text-xs font-medium text-muted-foreground uppercase tracking-wide mb-1.5">{title}</p>
      <table className="w-full text-sm">
        <tbody>
          {entries.map(([label, bucket]) => (
            <tr key={label} className="border-b border-border/50 last:border-0">
              <td className="py-1.5 pr-4 font-mono text-xs text-muted-foreground">{label}</td>
              <td className="py-1.5 pr-4 text-xs text-center tabular-nums">{bucket.n}</td>
              <td className="py-1.5">
                <CiBar accuracy={bucket.accuracy} ciLow={bucket.ci_low} ciHigh={bucket.ci_high} />
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  )
}

export function StratifiedTable({ data, className }: Props) {
  const hasDifficulty = Object.keys(data.by_difficulty ?? {}).length > 0
  const hasDbId = Object.keys(data.by_db_id ?? {}).length > 0

  if (!hasDifficulty && !hasDbId) return null

  return (
    <div className={cn("grid gap-4 pl-4 py-3 border-l-2 border-primary/20", className)}>
      {hasDifficulty && <SubTable title="By difficulty" rows={data.by_difficulty} />}
      {hasDbId && <SubTable title="By benchmark" rows={data.by_db_id} />}
    </div>
  )
}
