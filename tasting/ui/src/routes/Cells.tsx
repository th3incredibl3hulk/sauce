import { useNavigate } from "react-router-dom"
import { Settings, ChevronRight } from "lucide-react"
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import { Badge } from "@/components/ui/badge"
import { Skeleton } from "@/components/ui/skeleton"
import { Empty, EmptyHeader, EmptyTitle, EmptyDescription } from "@/components/ui/empty"
import { useCells } from "@/api/hooks"
import { ConfigHashChip } from "@/components/app/ConfigHashChip"
import { PreflightGates } from "@/components/app/PreflightGates"

export function Cells() {
  const navigate = useNavigate()
  const { data: cells, isLoading } = useCells()

  return (
    <div className="px-8 py-8 flex flex-col gap-6">
      <div className="flex items-center justify-between">
        <h2 className="font-heading text-2xl font-semibold tracking-tight flex items-center gap-2">
          <Settings className="size-5 text-primary" />
          Cells
        </h2>
      </div>
      <p className="text-sm text-muted-foreground -mt-4">
        Registered experiment configurations. Each cell is a frozen (engine, dataset, mode) tuple.
      </p>

      <div className="border border-border overflow-hidden">
        <Table>
          <TableHeader>
            <TableRow className="bg-muted/40">
              <TableHead>Cell ID</TableHead>
              <TableHead>Dataset</TableHead>
              <TableHead>Mode</TableHead>
              <TableHead>Engine</TableHead>
              <TableHead>Config hash</TableHead>
              <TableHead>Preflight</TableHead>
              <TableHead className="w-8" />
            </TableRow>
          </TableHeader>
          <TableBody>
            {isLoading && Array.from({ length: 4 }).map((_, i) => (
              <TableRow key={i}>
                {Array.from({ length: 7 }).map((_, j) => (
                  <TableCell key={j}><Skeleton className="h-4" /></TableCell>
                ))}
              </TableRow>
            ))}
            {!isLoading && (!cells || cells.length === 0) && (
              <TableRow>
                <TableCell colSpan={7}>
                  <Empty className="py-12"><EmptyHeader><EmptyTitle>No cells</EmptyTitle><EmptyDescription>Create a cell via the wizard or CLI.</EmptyDescription></EmptyHeader></Empty>
                </TableCell>
              </TableRow>
            )}
            {cells?.map((cell) => (
              <TableRow
                key={cell.cell_id}
                className="cursor-pointer hover:bg-accent/30"
                onClick={() => navigate(`/cells/${encodeURIComponent(cell.cell_id)}`)}
              >
                <TableCell className="font-mono text-xs">{cell.cell_id}</TableCell>
                <TableCell className="text-sm">{cell.dataset}</TableCell>
                <TableCell>
                  <Badge variant={cell.mode === "agentic" ? "default" : "secondary"} className="text-xs">
                    {cell.mode}
                  </Badge>
                </TableCell>
                <TableCell className="font-mono text-sm">{cell.engine_id}</TableCell>
                <TableCell>
                  <ConfigHashChip hash={cell.dry_run_config_hash} />
                </TableCell>
                <TableCell>
                  <PreflightGates gates={cell.preflight} />
                </TableCell>
                <TableCell>
                  <ChevronRight className="size-4 text-muted-foreground" />
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </div>
    </div>
  )
}
