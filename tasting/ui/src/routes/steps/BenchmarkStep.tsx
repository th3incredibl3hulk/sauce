import { useState } from "react"
import { cn } from "@/lib/utils"
import { Button } from "@/components/ui/button"
import { Input } from "@/components/ui/input"
import { Label } from "@/components/ui/label"
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group"
import { Badge } from "@/components/ui/badge"
import { Skeleton } from "@/components/ui/skeleton"
import { Separator } from "@/components/ui/separator"
import { useDatasets } from "@/api/hooks"
import { useWizardStore } from "@/store/wizard"
import type { DatasetOut } from "@/api/types"

function DatasetCard({ ds, selected, onSelect }: { ds: DatasetOut; selected: boolean; onSelect: () => void }) {
  return (
    <button
      onClick={onSelect}
      className={cn(
        "text-left border px-4 py-3 transition-colors card-lift",
        selected
          ? "border-primary bg-primary/5 shadow-sm"
          : "border-border hover:bg-accent/30"
      )}
    >
      <div className="flex items-start justify-between gap-2">
        <span className="font-mono text-sm font-medium">{ds.id}</span>
        {selected && <span className="size-2 rounded-full bg-primary shrink-0 mt-1.5" />}
      </div>
      <div className="flex gap-1.5 mt-2 flex-wrap">
        <Badge variant="outline" className="text-xs">{ds.version}</Badge>
        {ds.corpus_kind && (
          <Badge variant="secondary" className="text-xs">{ds.corpus_kind}</Badge>
        )}
      </div>
      {ds.tasks_count != null && (
        <p className="text-xs text-muted-foreground mt-1.5">{ds.tasks_count.toLocaleString()} tasks</p>
      )}
    </button>
  )
}

export function BenchmarkStep({ onBack, onNext }: { onBack: () => void; onNext: () => void }) {
  const store = useWizardStore()
  const { data: datasets, isLoading } = useDatasets()
  const [sliceInput, setSliceInput] = useState(store.slice)
  const [limitInput, setLimitInput] = useState(store.limit ? String(store.limit) : "")

  function selectDataset(ds: DatasetOut) {
    store.setBenchmark({ dataset: ds.id })
  }

  function handleNext() {
    store.setBenchmark({
      slice: sliceInput,
      limit: limitInput ? parseInt(limitInput) : null,
    })
    onNext()
  }

  const canNext = !!store.dataset

  return (
    <div className="flex flex-col gap-6">
      <div>
        <h3 className="font-heading text-lg font-semibold">Choose a benchmark</h3>
        <p className="text-sm text-muted-foreground mt-1">
          Select the dataset to evaluate against and the eval mode.
        </p>
      </div>

      {/* Dataset list */}
      <div className="flex flex-col gap-2">
        <Label>Dataset</Label>
        {isLoading ? (
          <div className="flex flex-col gap-2">
            {Array.from({ length: 3 }).map((_, i) => <Skeleton key={i} className="h-20" />)}
          </div>
        ) : datasets?.length === 0 ? (
          <p className="text-sm text-muted-foreground">No datasets available. Run <code className="text-xs">tasting setup</code> first.</p>
        ) : (
          <div className="grid gap-2">
            {datasets?.map((ds) => (
              <DatasetCard
                key={ds.id}
                ds={ds}
                selected={store.dataset === ds.id}
                onSelect={() => selectDataset(ds)}
              />
            ))}
          </div>
        )}
      </div>

      {/* Mode */}
      <div className="flex flex-col gap-2">
        <Label>Evaluation mode</Label>
        <ToggleGroup
          type="single"
          value={store.mode}
          onValueChange={(v) => v && store.setBenchmark({ mode: v as "retrieval-only" | "agentic" })}
          className="border border-border self-start"
        >
          <ToggleGroupItem value="retrieval-only" className="text-sm px-4">Retrieval-only</ToggleGroupItem>
          <ToggleGroupItem value="agentic" className="text-sm px-4">Agentic</ToggleGroupItem>
        </ToggleGroup>
        <p className="text-xs text-muted-foreground">
          {store.mode === "retrieval-only"
            ? "Cheap, deterministic. Tests recall@k, MRR, NDCG. No LLM calls."
            : "Full agent loop with Claude. Tests answer correctness, cost-per-correct, retrieval attribution."}
        </p>
      </div>

      {/* Optional slice / limit */}
      <div className="grid grid-cols-2 gap-4">
        <div className="flex flex-col gap-1.5">
          <Label htmlFor="slice">Slice (optional)</Label>
          <Input
            id="slice"
            placeholder='difficulty="medium"'
            value={sliceInput}
            onChange={(e) => setSliceInput(e.target.value)}
            className="font-mono text-sm"
          />
          <p className="text-xs text-muted-foreground">Filter tasks before running.</p>
        </div>
        <div className="flex flex-col gap-1.5">
          <Label htmlFor="limit">Limit (optional)</Label>
          <Input
            id="limit"
            type="number"
            placeholder="All tasks"
            value={limitInput}
            onChange={(e) => setLimitInput(e.target.value)}
            className="font-mono text-sm"
          />
          <p className="text-xs text-muted-foreground">Cap number of tasks for a quick smoke test.</p>
        </div>
      </div>

      <Separator />

      <div className="flex justify-between">
        <Button variant="outline" onClick={onBack}>← Back</Button>
        <Button onClick={handleNext} disabled={!canNext}>Continue →</Button>
      </div>
    </div>
  )
}
