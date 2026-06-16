import { useState } from "react"
import { useNavigate } from "react-router-dom"
import { ChevronDown, ChevronUp, AlertCircle, Loader } from "lucide-react"
import { Button } from "@/components/ui/button"
import { Switch } from "@/components/ui/switch"
import { Label } from "@/components/ui/label"
import { Separator } from "@/components/ui/separator"
import { AlertDialog, AlertDialogAction, AlertDialogCancel, AlertDialogContent, AlertDialogDescription, AlertDialogFooter, AlertDialogHeader, AlertDialogTitle, AlertDialogTrigger } from "@/components/ui/alert-dialog"
import { Alert, AlertDescription } from "@/components/ui/alert"
import { useCreateRun, useCreateCell } from "@/api/hooks"
import { useWizardStore } from "@/store/wizard"
import { wizardToCellRequest, toYaml, extractEvaluatorsFromYaml } from "@/lib/yaml"
import { YamlPreview } from "@/components/app/YamlPreview"
import { PreflightGates } from "@/components/app/PreflightGates"

export function ReviewStep({ onBack }: { onBack: () => void }) {
  const store = useWizardStore()
  const navigate = useNavigate()
  const createCell = useCreateCell()
  const createRun = useCreateRun()
  const [advancedOpen, setAdvancedOpen] = useState(false)
  const [launching, setLaunching] = useState(false)

  const req = wizardToCellRequest(store)
  const yamlPreview = toYaml(req)
  const probeFailed = store.probeStatus === "error" || (store.probeStatus === "warn" && store.preflight.some((g) => !g.ok))

  async function launch() {
    setLaunching(true)
    try {
      // If we don't have a cellId yet (probe ran async), create the cell now
      let cellId = store.cellId
      if (!cellId) {
        const cell = await createCell.mutateAsync(req)
        cellId = cell.cell_id
        const evaluators = cell.yaml_repr ? extractEvaluatorsFromYaml(cell.yaml_repr) : null
        store.setReview({
          cellId,
          preflight: cell.preflight,
          dryRunHash: cell.dry_run_config_hash,
          evaluators: evaluators?.length ? evaluators : null,
        })
      }
      const run = await createRun.mutateAsync({
        cell_id: cellId,
        slice: store.slice || undefined,
        limit: store.limit ?? undefined,
      })
      store.reset()
      navigate(`/runs/${run.run_id}`)
    } catch (e) {
      setLaunching(false)
      store.setReview({ probeStatus: "error", probeMessage: (e as Error).message })
    }
  }

  const summary = [
    { label: "Engine", value: store.engineType === "http" ? store.engineUrl : store.engineCommand },
    { label: "Dataset", value: store.dataset },
    { label: "Mode", value: store.mode },
    ...(store.slice ? [{ label: "Slice", value: store.slice }] : []),
    ...(store.limit ? [{ label: "Limit", value: String(store.limit) }] : []),
  ]

  return (
    <div className="flex flex-col gap-6">
      <div>
        <h3 className="font-heading text-lg font-semibold">Review & launch</h3>
        <p className="text-sm text-muted-foreground mt-1">
          Confirm the configuration and launch the run.
        </p>
      </div>

      {/* Summary */}
      <div className="border border-border divide-y divide-border overflow-hidden">
        {summary.map(({ label, value }) => (
          <div key={label} className="flex items-center justify-between px-4 py-2.5">
            <span className="text-sm text-muted-foreground">{label}</span>
            <span className="font-mono text-sm">{value}</span>
          </div>
        ))}
      </div>

      {/* YAML preview */}
      <YamlPreview
        yaml={yamlPreview}
        hash={store.dryRunHash ?? undefined}
      />

      {/* Preflight */}
      {store.preflight.length > 0 && (
        <div className="flex flex-col gap-2">
          <p className="text-xs font-medium text-muted-foreground uppercase tracking-wide">Preflight</p>
          <PreflightGates gates={store.preflight} loading={store.probeStatus === "probing"} />
        </div>
      )}
      {store.probeStatus === "probing" && store.preflight.length === 0 && (
        <div className="flex items-center gap-2 text-sm text-muted-foreground">
          <Loader className="size-3.5 animate-spin" />
          Running preflight checks…
        </div>
      )}

      {/* Error */}
      {store.probeStatus === "error" && store.probeMessage && (
        <Alert variant="destructive">
          <AlertCircle className="size-4" />
          <AlertDescription>{store.probeMessage}</AlertDescription>
        </Alert>
      )}

      {/* Advanced: evaluator toggles */}
      <div className="border border-border overflow-hidden">
        <button
          className="flex items-center justify-between w-full px-4 py-3 text-sm hover:bg-accent/30 transition-colors"
          onClick={() => setAdvancedOpen((v) => !v)}
        >
          <span className="font-medium">Advanced — evaluators</span>
          {advancedOpen ? <ChevronUp className="size-4 text-muted-foreground" /> : <ChevronDown className="size-4 text-muted-foreground" />}
        </button>
        {advancedOpen && (
          <div className="px-4 pb-4 flex flex-col gap-3 border-t border-border">
            {store.evaluators?.length ? (
              <>
                <p className="text-xs text-muted-foreground mt-3">
                  Auto-selected from dataset defaults. Toggle off to exclude an evaluator.
                </p>
                {store.evaluators.map((ev) => (
                  <div key={ev} className="flex items-center justify-between">
                    <Label className="font-mono text-sm" htmlFor={`ev-${ev}`}>{ev}</Label>
                    <Switch id={`ev-${ev}`} defaultChecked />
                  </div>
                ))}
              </>
            ) : (
              <p className="text-xs text-muted-foreground mt-3">
                Evaluators will be auto-selected from dataset defaults.
                {!store.cellId && " They'll appear here after the engine probe completes."}
              </p>
            )}
          </div>
        )}
      </div>

      <Separator />

      <div className="flex justify-between items-center">
        <Button variant="outline" onClick={onBack} disabled={launching}>← Back</Button>

        {probeFailed ? (
          <AlertDialog>
            <AlertDialogTrigger asChild>
              <Button variant="outline" className="border-warning/40 text-warning-foreground hover:bg-warning/5" disabled={launching}>
                {launching ? <Loader className="size-3.5 animate-spin mr-2" /> : null}
                Launch anyway
              </Button>
            </AlertDialogTrigger>
            <AlertDialogContent>
              <AlertDialogHeader>
                <AlertDialogTitle>Engine probe failed</AlertDialogTitle>
                <AlertDialogDescription>
                  The MCP probe couldn't connect to your engine. The run may fail immediately. Launch anyway?
                </AlertDialogDescription>
              </AlertDialogHeader>
              <AlertDialogFooter>
                <AlertDialogCancel>Cancel</AlertDialogCancel>
                <AlertDialogAction onClick={launch}>Launch anyway</AlertDialogAction>
              </AlertDialogFooter>
            </AlertDialogContent>
          </AlertDialog>
        ) : (
          <Button onClick={launch} disabled={launching} className="min-w-32">
            {launching ? <Loader className="size-3.5 animate-spin mr-2" /> : null}
            {launching ? "Launching…" : "Launch run →"}
          </Button>
        )}
      </div>
    </div>
  )
}
