import { useState } from "react"
import { useNavigate } from "react-router-dom"
import { ChevronDown, ChevronRight, GitCompare, Trophy } from "lucide-react"
import { Button } from "@/components/ui/button"
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import { Badge } from "@/components/ui/badge"
import { Skeleton } from "@/components/ui/skeleton"
import { Checkbox } from "@/components/ui/checkbox"
import { Empty, EmptyHeader, EmptyTitle, EmptyDescription } from "@/components/ui/empty"
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select"
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group"
import { cn } from "@/lib/utils"
import { fmtAccuracy, fmtCost, fmtDate } from "@/lib/format"
import { useLeaderboard, useDatasets } from "@/api/hooks"
import { ConfigHashChip } from "@/components/app/ConfigHashChip"
import { StratifiedTable } from "@/components/app/StratifiedTable"

export function Home() {
  const navigate = useNavigate()
  const [dataset, setDataset] = useState("__all__")
  const [mode, setMode] = useState("")
  const [engine] = useState("")
  const [official, setOfficial] = useState(false)
  const [expanded, setExpanded] = useState<Set<string>>(new Set())
  const [selected, setSelected] = useState<Set<string>>(new Set())

  const { data: rows, isLoading } = useLeaderboard({ dataset: dataset === "__all__" ? "" : dataset, mode, engine, official })
  const { data: datasets } = useDatasets()

  // Group comparable rows by config_hash
  const hashGroups = new Map<string, number>()
  rows?.forEach((r) => {
    hashGroups.set(r.config_hash, (hashGroups.get(r.config_hash) ?? 0) + 1)
  })

  function toggleExpand(id: string) {
    setExpanded((prev) => {
      const next = new Set(prev)
      next.has(id) ? next.delete(id) : next.add(id)
      return next
    })
  }

  function toggleSelect(id: string) {
    setSelected((prev) => {
      const next = new Set(prev)
      if (next.has(id)) {
        next.delete(id)
      } else {
        if (next.size >= 2) {
          const first = next.values().next().value
          next.delete(first!)
        }
        next.add(id)
      }
      return next
    })
  }

  const [runA, runB] = [...selected]

  return (
    <div className="px-8 py-8 flex flex-col gap-6">
      {/* Header */}
      <div className="flex items-start justify-between">
        <div>
          <h2 className="font-heading text-2xl font-semibold tracking-tight flex items-center gap-2">
            <Trophy className="size-5 text-primary" />
            Leaderboard
          </h2>
          <p className="text-sm text-muted-foreground mt-1">
            Select two runs to compare head-to-head.
          </p>
        </div>
        {selected.size === 2 && (
          <Button
            onClick={() => navigate(`/compare/${runA}/${runB}`)}
            variant="outline"
            className="gap-2"
          >
            <GitCompare className="size-4" data-icon="inline-start" />
            Compare selected
          </Button>
        )}
      </div>

      {/* Filter bar */}
      <div className="flex flex-wrap items-center gap-3">
        <Select value={dataset} onValueChange={setDataset}>
          <SelectTrigger className="w-52 text-sm">
            <SelectValue placeholder="All datasets" />
          </SelectTrigger>
          <SelectContent>
            <SelectItem value="__all__">All datasets</SelectItem>
            {datasets?.map((d) => (
              <SelectItem key={d.id} value={d.id}>{d.id}</SelectItem>
            ))}
          </SelectContent>
        </Select>

        <ToggleGroup
          type="single"
          value={mode}
          onValueChange={(v) => setMode(v)}
          className="border border-border"
        >
          <ToggleGroupItem value="" className="text-xs px-3">All</ToggleGroupItem>
          <ToggleGroupItem value="retrieval-only" className="text-xs px-3">Retrieval</ToggleGroupItem>
          <ToggleGroupItem value="agentic" className="text-xs px-3">Agentic</ToggleGroupItem>
        </ToggleGroup>

        <label className="flex items-center gap-2 text-sm cursor-pointer">
          <Checkbox
            checked={official}
            onCheckedChange={(v) => setOfficial(!!v)}
            id="official"
          />
          Official only
        </label>
      </div>

      {/* Table */}
      <div className="border border-border overflow-hidden">
        <Table>
          <TableHeader>
            <TableRow className="bg-muted/40">
              <TableHead className="w-8" />
              <TableHead className="w-8" />
              <TableHead>Config hash</TableHead>
              <TableHead>Engine</TableHead>
              <TableHead>Dataset</TableHead>
              <TableHead>Mode</TableHead>
              <TableHead className="text-right">n</TableHead>
              <TableHead className="text-right">Accuracy</TableHead>
              <TableHead className="text-right">Cost</TableHead>
              <TableHead>Started</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {isLoading && (
              Array.from({ length: 5 }).map((_, i) => (
                <TableRow key={i}>
                  {Array.from({ length: 10 }).map((_, j) => (
                    <TableCell key={j}><Skeleton className="h-4 w-full" /></TableCell>
                  ))}
                </TableRow>
              ))
            )}

            {!isLoading && rows?.length === 0 && (
              <TableRow>
                <TableCell colSpan={10}>
                  <Empty className="py-16"><EmptyHeader><EmptyTitle>No runs yet</EmptyTitle><EmptyDescription>Launch your first run from the wizard to see results here.</EmptyDescription></EmptyHeader></Empty>
                </TableCell>
              </TableRow>
            )}

            {rows?.map((row) => {
              const isExpanded = expanded.has(row.run_id)
              const isSelected = selected.has(row.run_id)
              const comparable = (hashGroups.get(row.config_hash) ?? 0) > 1

              return [
                <TableRow
                  key={row.run_id}
                  className={cn(
                    "group cursor-pointer",
                    isSelected && "bg-primary/5",
                    comparable && "border-l-2 border-l-primary/30"
                  )}
                  onClick={() => navigate(`/runs/${row.run_id}`)}
                >
                  <TableCell onClick={(e) => { e.stopPropagation(); toggleSelect(row.run_id) }}>
                    <Checkbox
                      checked={isSelected}
                      aria-label="Select for comparison"
                      onClick={(e) => e.stopPropagation()}
                      onCheckedChange={() => toggleSelect(row.run_id)}
                    />
                  </TableCell>
                  <TableCell onClick={(e) => { e.stopPropagation(); toggleExpand(row.run_id) }}>
                    {row.stratified ? (
                      <button className="text-muted-foreground hover:text-foreground">
                        {isExpanded ? <ChevronDown className="size-4" /> : <ChevronRight className="size-4" />}
                      </button>
                    ) : null}
                  </TableCell>
                  <TableCell>
                    <ConfigHashChip hash={row.config_hash} comparable={comparable} />
                  </TableCell>
                  <TableCell className="font-mono text-sm">{row.engine ?? "—"}</TableCell>
                  <TableCell>
                    <span className="text-sm">{row.dataset}</span>
                  </TableCell>
                  <TableCell>
                    <Badge variant={row.mode === "agentic" ? "default" : "secondary"} className="text-xs">
                      {row.mode}
                    </Badge>
                  </TableCell>
                  <TableCell className="text-right font-mono text-sm tabular-nums">{row.totals.n}</TableCell>
                  <TableCell className="text-right">
                    <span className="font-mono text-sm font-medium tabular-nums">
                      {fmtAccuracy(row.totals.correct, row.totals.n)}
                    </span>
                  </TableCell>
                  <TableCell className="text-right font-mono text-sm tabular-nums text-muted-foreground">
                    {fmtCost(row.totals.cost_usd)}
                  </TableCell>
                  <TableCell className="text-sm text-muted-foreground">{fmtDate(row.started)}</TableCell>
                </TableRow>,

                isExpanded && row.stratified && (
                  <TableRow key={`${row.run_id}-strat`} className="bg-muted/20">
                    <TableCell colSpan={10} className="py-0">
                      <StratifiedTable data={row.stratified} className="my-3" />
                    </TableCell>
                  </TableRow>
                )
              ]
            })}
          </TableBody>
        </Table>
      </div>
    </div>
  )
}
