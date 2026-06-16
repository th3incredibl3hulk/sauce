import { useParams, useNavigate } from "react-router-dom"
import { ChevronLeft, Play } from "lucide-react"
import { Button } from "@/components/ui/button"
import { Skeleton } from "@/components/ui/skeleton"
import { useCell, useCreateRun } from "@/api/hooks"
import { YamlPreview } from "@/components/app/YamlPreview"
import { PreflightGates } from "@/components/app/PreflightGates"
import { Badge } from "@/components/ui/badge"

export function CellDetail() {
  const { cellId } = useParams<{ cellId: string }>()
  const navigate = useNavigate()
  const { data: cell, isLoading } = useCell(decodeURIComponent(cellId!))
  const createRun = useCreateRun()

  async function launchRun() {
    const run = await createRun.mutateAsync({ cell_id: cell!.cell_id })
    navigate(`/runs/${run.run_id}`)
  }

  if (isLoading) {
    return (
      <div className="px-8 py-8 flex flex-col gap-4">
        <Skeleton className="h-4 w-32" />
        <Skeleton className="h-8 w-64" />
        <Skeleton className="h-40 w-full" />
      </div>
    )
  }

  if (!cell) return null

  return (
    <div className="px-8 py-8 flex flex-col gap-6">
      <div className="flex items-center gap-1 text-sm text-muted-foreground">
        <button onClick={() => navigate("/cells")} className="hover:text-foreground flex items-center gap-1">
          <ChevronLeft className="size-3.5" />
          Cells
        </button>
        <span>/</span>
        <span className="font-mono text-xs">{cell.cell_id}</span>
      </div>

      <div className="flex items-start justify-between">
        <div>
          <h2 className="font-heading text-2xl font-semibold tracking-tight font-mono">{cell.cell_id}</h2>
          <div className="flex gap-2 mt-2">
            <Badge variant="secondary">{cell.dataset}</Badge>
            <Badge variant={cell.mode === "agentic" ? "default" : "secondary"}>{cell.mode}</Badge>
            <Badge variant="outline" className="font-mono">{cell.engine_id}</Badge>
          </div>
        </div>
        <Button onClick={launchRun} disabled={createRun.isPending} className="gap-2">
          <Play className="size-3.5" data-icon="inline-start" />
          Launch run
        </Button>
      </div>

      {cell.preflight.length > 0 && (
        <div className="flex flex-col gap-2">
          <p className="text-xs font-medium text-muted-foreground uppercase tracking-wide">Preflight</p>
          <PreflightGates gates={cell.preflight} />
        </div>
      )}

      {cell.yaml_repr && <YamlPreview yaml={cell.yaml_repr} hash={cell.dry_run_config_hash} />}
    </div>
  )
}
