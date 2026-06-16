import { useState } from "react"
import { useParams, useNavigate } from "react-router-dom"
import { ChevronLeft, Search } from "lucide-react"
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import { Button } from "@/components/ui/button"
import { Badge } from "@/components/ui/badge"
import { Input } from "@/components/ui/input"
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group"
import { Sheet, SheetContent, SheetHeader, SheetTitle } from "@/components/ui/sheet"
import { Skeleton } from "@/components/ui/skeleton"
import { Empty, EmptyHeader, EmptyTitle, EmptyDescription } from "@/components/ui/empty"
import { CheckCircle, XCircle } from "lucide-react"
import { fmtCost, fmtMs } from "@/lib/format"
import { useVerdicts, useTrace } from "@/api/hooks"
import { TraceTimeline } from "@/components/app/TraceTimeline"
import type { VerdictOut } from "@/api/types"

function TraceSheet({ runId, taskId, verdict, onClose }: { runId: string; taskId: string; verdict: VerdictOut; onClose: () => void }) {
  const { data, isLoading, error } = useTrace(runId, taskId)
  const is413 = error?.message?.includes("413")

  return (
    <Sheet open onOpenChange={onClose}>
      <SheetContent side="right" className="w-[min(90vw,1100px)] max-w-none flex flex-col p-0 gap-0">
        <SheetHeader className="px-6 py-4 border-b border-border">
          <SheetTitle className="flex items-center gap-2 font-mono text-sm">
            {verdict.correct
              ? <CheckCircle className="size-4 text-success" />
              : <XCircle className="size-4 text-destructive" />
            }
            {taskId}
          </SheetTitle>
          <div className="flex gap-4 text-xs text-muted-foreground font-mono mt-1">
            <span>{verdict.turns} turns</span>
            <span>{fmtCost(verdict.cost_usd)}</span>
            <span>{fmtMs(verdict.ms)}</span>
            {verdict.error_type && <Badge variant="destructive" className="text-xs">{verdict.error_type}</Badge>}
          </div>
        </SheetHeader>

        <div className="flex-1 overflow-hidden px-6 py-4">
          {isLoading && <div className="flex flex-col gap-2">{Array.from({ length: 8 }).map((_, i) => <Skeleton key={i} className="h-10" />)}</div>}
          {is413 && (
            <Empty><EmptyHeader><EmptyTitle>Trace too large</EmptyTitle><EmptyDescription>This trace exceeds 10MB. Paging support is planned for v0.1.</EmptyDescription></EmptyHeader></Empty>
          )}
          {!isLoading && !is413 && data && (
            <TraceTimeline events={data} className="h-full" />
          )}
        </div>
      </SheetContent>
    </Sheet>
  )
}

export function RunVerdicts() {
  const { runId } = useParams<{ runId: string }>()
  const navigate = useNavigate()
  const [correctFilter, setCorrectFilter] = useState<boolean | undefined>(undefined)
  const [search, setSearch] = useState("")
  const [sheetVerdict, setSheetVerdict] = useState<VerdictOut | null>(null)

  const { data, fetchNextPage, hasNextPage, isFetchingNextPage, isLoading } = useVerdicts({
    runId: runId!,
    correct: correctFilter,
    limit: 50,
  })

  const allVerdicts = data?.pages.flatMap((p) => p.verdicts) ?? []
  const filtered = search
    ? allVerdicts.filter((v) => v.task_id.toLowerCase().includes(search.toLowerCase()))
    : allVerdicts

  return (
    <div className="px-8 py-8 flex flex-col gap-6">
      <div className="flex items-center gap-2 text-sm text-muted-foreground">
        <button onClick={() => navigate(`/runs/${runId}`)} className="hover:text-foreground flex items-center gap-1">
          <ChevronLeft className="size-3.5" />
          Run
        </button>
        <span>/</span>
        <span>Verdicts</span>
      </div>

      <div className="flex items-center justify-between">
        <h2 className="font-heading text-2xl font-semibold tracking-tight">Verdicts</h2>
      </div>

      {/* Filters */}
      <div className="flex items-center gap-3 flex-wrap">
        <ToggleGroup
          type="single"
          value={correctFilter === undefined ? "all" : String(correctFilter)}
          onValueChange={(v) => {
            if (v === "all" || !v) setCorrectFilter(undefined)
            else setCorrectFilter(v === "true")
          }}
          className="border border-border"
        >
          <ToggleGroupItem value="all" className="text-xs px-3">All</ToggleGroupItem>
          <ToggleGroupItem value="true" className="text-xs px-3">Correct</ToggleGroupItem>
          <ToggleGroupItem value="false" className="text-xs px-3">Wrong</ToggleGroupItem>
        </ToggleGroup>

        <div className="relative">
          <Search className="absolute left-2.5 top-1/2 -translate-y-1/2 size-3.5 text-muted-foreground" />
          <Input
            placeholder="Search task ID…"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            className="pl-8 h-8 w-56 text-sm"
          />
        </div>
      </div>

      {/* Table */}
      <div className="border border-border overflow-hidden">
        <Table>
          <TableHeader>
            <TableRow className="bg-muted/40">
              <TableHead className="w-8" />
              <TableHead>Task</TableHead>
              <TableHead>Mode</TableHead>
              <TableHead className="text-right">Turns</TableHead>
              <TableHead className="text-right">Cost</TableHead>
              <TableHead className="text-right">Latency</TableHead>
              <TableHead>Error</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {isLoading && Array.from({ length: 8 }).map((_, i) => (
              <TableRow key={i}>
                {Array.from({ length: 7 }).map((_, j) => (
                  <TableCell key={j}><Skeleton className="h-4" /></TableCell>
                ))}
              </TableRow>
            ))}

            {!isLoading && filtered.length === 0 && (
              <TableRow>
                <TableCell colSpan={7}>
                  <Empty className="py-12"><EmptyHeader><EmptyTitle>No verdicts found</EmptyTitle><EmptyDescription>Try changing the filter.</EmptyDescription></EmptyHeader></Empty>
                </TableCell>
              </TableRow>
            )}

            {filtered.map((v) => (
              <TableRow
                key={v.task_id}
                className="cursor-pointer hover:bg-accent/30"
                onClick={() => setSheetVerdict(v)}
              >
                <TableCell>
                  {v.correct
                    ? <CheckCircle className="size-4 text-success" />
                    : <XCircle className="size-4 text-destructive" />
                  }
                </TableCell>
                <TableCell className="font-mono text-xs">{v.task_id}</TableCell>
                <TableCell>
                  <Badge variant="secondary" className="text-xs">{v.mode}</Badge>
                </TableCell>
                <TableCell className="text-right font-mono text-sm tabular-nums">{v.turns}</TableCell>
                <TableCell className="text-right font-mono text-sm tabular-nums text-muted-foreground">{fmtCost(v.cost_usd)}</TableCell>
                <TableCell className="text-right font-mono text-sm tabular-nums text-muted-foreground">{fmtMs(v.ms)}</TableCell>
                <TableCell>
                  {v.error_type && (
                    <Badge variant="destructive" className="text-xs">{v.error_type}</Badge>
                  )}
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </div>

      {hasNextPage && (
        <Button
          variant="outline"
          onClick={() => fetchNextPage()}
          disabled={isFetchingNextPage}
          className="self-center"
        >
          {isFetchingNextPage ? "Loading…" : "Load more"}
        </Button>
      )}

      {sheetVerdict && (
        <TraceSheet
          runId={runId!}
          taskId={sheetVerdict.task_id}
          verdict={sheetVerdict}
          onClose={() => setSheetVerdict(null)}
        />
      )}
    </div>
  )
}
