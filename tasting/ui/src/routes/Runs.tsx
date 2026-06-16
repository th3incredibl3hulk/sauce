import { useNavigate } from "react-router-dom"
import { FlaskConical } from "lucide-react"
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import { Skeleton } from "@/components/ui/skeleton"
import { Empty, EmptyHeader, EmptyTitle, EmptyDescription } from "@/components/ui/empty"
import { Button } from "@/components/ui/button"
import { fmtDate, fmtAccuracy, fmtCost } from "@/lib/format"
import { useRuns } from "@/api/hooks"
import { StateBadge } from "@/components/app/StateBadge"

export function Runs() {
  const navigate = useNavigate()
  const { data: runs, isLoading } = useRuns()

  return (
    <div className="px-8 py-8 flex flex-col gap-6">
      <div className="flex items-center justify-between">
        <h2 className="font-heading text-2xl font-semibold tracking-tight flex items-center gap-2">
          <FlaskConical className="size-5 text-primary" />
          Runs
        </h2>
        <Button onClick={() => navigate("/new")} size="sm">New run</Button>
      </div>

      <div className="border border-border overflow-hidden">
        <Table>
          <TableHeader>
            <TableRow className="bg-muted/40">
              <TableHead>Run ID</TableHead>
              <TableHead>Dataset</TableHead>
              <TableHead>Engine</TableHead>
              <TableHead>State</TableHead>
              <TableHead className="text-right">n</TableHead>
              <TableHead className="text-right">Accuracy</TableHead>
              <TableHead className="text-right">Cost</TableHead>
              <TableHead>Started</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {isLoading && Array.from({ length: 5 }).map((_, i) => (
              <TableRow key={i}>
                {Array.from({ length: 8 }).map((_, j) => (
                  <TableCell key={j}><Skeleton className="h-4" /></TableCell>
                ))}
              </TableRow>
            ))}
            {!isLoading && (!runs || runs.length === 0) && (
              <TableRow>
                <TableCell colSpan={8}>
                  <Empty className="py-16"><EmptyHeader><EmptyTitle>No runs yet</EmptyTitle><EmptyDescription>Launch a run from the wizard.</EmptyDescription></EmptyHeader></Empty>
                </TableCell>
              </TableRow>
            )}
            {runs?.map((run) => (
              <TableRow
                key={run.run_id}
                className="cursor-pointer hover:bg-accent/30"
                onClick={() => navigate(`/runs/${run.run_id}`)}
              >
                <TableCell className="font-mono text-xs">{run.run_id.slice(0, 24)}…</TableCell>
                <TableCell className="text-sm">{run.dataset}</TableCell>
                <TableCell className="font-mono text-sm">—</TableCell>
                <TableCell><StateBadge state={run.state} size="sm" /></TableCell>
                <TableCell className="text-right font-mono text-sm tabular-nums">
                  {run.totals?.n ?? "—"}
                </TableCell>
                <TableCell className="text-right font-mono text-sm tabular-nums">
                  {run.totals ? fmtAccuracy(run.totals.correct, run.totals.n) : "—"}
                </TableCell>
                <TableCell className="text-right font-mono text-sm tabular-nums text-muted-foreground">
                  {run.totals ? fmtCost(run.totals.cost_usd) : "—"}
                </TableCell>
                <TableCell className="text-sm text-muted-foreground">{fmtDate(run.started)}</TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </div>
    </div>
  )
}
