import { useEffect, useState } from "react"
import { Plus, Trash2, Loader, AlertCircle, CheckCircle } from "lucide-react"
import { Button } from "@/components/ui/button"
import { Input } from "@/components/ui/input"
import { Label } from "@/components/ui/label"
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group"
import { Alert, AlertDescription } from "@/components/ui/alert"
import { Separator } from "@/components/ui/separator"
import { useCreateCell } from "@/api/hooks"
import { useWizardStore } from "@/store/wizard"
import { wizardToCellRequest, extractEvaluatorsFromYaml } from "@/lib/yaml"

export function EngineStep({ onNext }: { onNext: () => void }) {
  const store = useWizardStore()
  const createCell = useCreateCell()
  const [headers, setHeaders] = useState<{ key: string; value: string }[]>(
    Object.entries(store.engineHeaders).map(([key, value]) => ({ key, value }))
  )
  const [args, setArgs] = useState(store.engineArgs.join(" "))

  // Async probe: fires in background when URL/command changes
  useEffect(() => {
    const req = wizardToCellRequest(store)
    if (!req.dataset) return  // can't probe yet without a dataset placeholder
    // We probe against the first available dataset — it's just a preflight check
  }, [store.engineUrl, store.engineCommand, store.engineType])

  function save() {
    // Persist headers
    const h = Object.fromEntries(headers.filter((r) => r.key).map((r) => [r.key, r.value]))
    const a = args.split(/\s+/).filter(Boolean)
    store.setEngine({ engineHeaders: h, engineArgs: a })
  }

  function handleNext() {
    save()
    // Fire async probe — don't block
    store.setEngine({ probeStatus: "probing", probeMessage: null })
    const req = wizardToCellRequest({ ...store, engineHeaders: Object.fromEntries(headers.filter((r) => r.key).map((r) => [r.key, r.value])), engineArgs: args.split(/\s+/).filter(Boolean) })
    if (store.dataset) {
      createCell.mutateAsync(req).then((cell) => {
        const evaluators = cell.yaml_repr ? extractEvaluatorsFromYaml(cell.yaml_repr) : null
        store.setReview({
          probeStatus: cell.preflight.every((g) => g.ok) ? "ok" : "warn",
          preflight: cell.preflight,
          dryRunHash: cell.dry_run_config_hash,
          cellId: cell.cell_id,
          evaluators: evaluators?.length ? evaluators : null,
        })
      }).catch((e: Error) => {
        store.setReview({ probeStatus: "error", probeMessage: e.message })
      })
    }
    onNext()
  }

  const canNext = store.engineType === "http" ? !!store.engineUrl : !!store.engineCommand

  return (
    <div className="flex flex-col gap-6">
      <div>
        <h3 className="font-heading text-lg font-semibold">Register your engine</h3>
        <p className="text-sm text-muted-foreground mt-1">
          Point to your MCP server — either an HTTP endpoint or a stdio command.
        </p>
      </div>

      {/* Transport type */}
      <div className="flex flex-col gap-2">
        <Label>Transport</Label>
        <ToggleGroup
          type="single"
          value={store.engineType}
          onValueChange={(v) => v && store.setEngine({ engineType: v as "http" | "stdio" })}
          className="border border-border self-start"
        >
          <ToggleGroupItem value="http" className="text-sm px-4">HTTP</ToggleGroupItem>
          <ToggleGroupItem value="stdio" className="text-sm px-4">stdio</ToggleGroupItem>
        </ToggleGroup>
      </div>

      {store.engineType === "http" ? (
        <>
          <div className="flex flex-col gap-2">
            <Label htmlFor="engine-url">MCP URL</Label>
            <Input
              id="engine-url"
              placeholder="http://localhost:9000/mcp"
              value={store.engineUrl}
              onChange={(e) => store.setEngine({ engineUrl: e.target.value })}
              className="font-mono"
            />
          </div>

          <div className="flex flex-col gap-2">
            <div className="flex items-center justify-between">
              <Label>Headers (optional)</Label>
              <Button
                variant="ghost"
                size="sm"
                className="h-7 gap-1"
                onClick={() => setHeaders((prev) => [...prev, { key: "", value: "" }])}
              >
                <Plus className="size-3" data-icon="inline-start" />
                Add header
              </Button>
            </div>
            {headers.map((h, i) => (
              <div key={i} className="flex gap-2">
                <Input
                  placeholder="Authorization"
                  value={h.key}
                  onChange={(e) => setHeaders((prev) => prev.map((r, j) => j === i ? { ...r, key: e.target.value } : r))}
                  className="font-mono text-sm"
                />
                <Input
                  placeholder="Bearer …"
                  value={h.value}
                  onChange={(e) => setHeaders((prev) => prev.map((r, j) => j === i ? { ...r, value: e.target.value } : r))}
                  className="font-mono text-sm"
                />
                <Button
                  variant="ghost"
                  size="icon"
                  className="shrink-0 text-muted-foreground hover:text-destructive"
                  onClick={() => setHeaders((prev) => prev.filter((_, j) => j !== i))}
                >
                  <Trash2 className="size-3.5" />
                </Button>
              </div>
            ))}
          </div>
        </>
      ) : (
        <>
          <div className="flex flex-col gap-2">
            <Label htmlFor="engine-id">Engine ID (optional)</Label>
            <Input
              id="engine-id"
              placeholder="my-rag-engine"
              value={store.engineId}
              onChange={(e) => store.setEngine({ engineId: e.target.value })}
              className="font-mono"
            />
          </div>
          <div className="flex flex-col gap-2">
            <Label htmlFor="engine-cmd">Command</Label>
            <Input
              id="engine-cmd"
              placeholder="python mcp_shim.py"
              value={store.engineCommand}
              onChange={(e) => store.setEngine({ engineCommand: e.target.value })}
              className="font-mono"
            />
          </div>
          <div className="flex flex-col gap-2">
            <Label htmlFor="engine-args">Arguments (space-separated)</Label>
            <Input
              id="engine-args"
              placeholder="--port 9000 --debug"
              value={args}
              onChange={(e) => setArgs(e.target.value)}
              className="font-mono"
            />
          </div>
        </>
      )}

      {/* Probe status inline */}
      {store.probeStatus === "probing" && (
        <div className="flex items-center gap-2 text-sm text-muted-foreground">
          <Loader className="size-3.5 animate-spin" />
          Probing engine in background…
        </div>
      )}
      {store.probeStatus === "ok" && (
        <div className="flex items-center gap-2 text-sm text-success">
          <CheckCircle className="size-3.5" />
          Engine probe succeeded
        </div>
      )}
      {store.probeStatus === "error" && (
        <Alert variant="destructive">
          <AlertCircle className="size-4" />
          <AlertDescription>{store.probeMessage ?? "Probe failed"}</AlertDescription>
        </Alert>
      )}

      <Separator />

      <div className="flex justify-end">
        <Button onClick={handleNext} disabled={!canNext}>
          Continue →
        </Button>
      </div>
    </div>
  )
}
