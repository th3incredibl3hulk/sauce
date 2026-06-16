import { useEffect, useRef, useState } from "react"
import { useParams, useNavigate, Link } from "react-router-dom"
import { Trash2, ChevronLeft, ExternalLink } from "lucide-react"
import { Button } from "@/components/ui/button"
import { Progress } from "@/components/ui/progress"
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs"
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card"
import { Alert, AlertDescription } from "@/components/ui/alert"
import { AlertDialog, AlertDialogAction, AlertDialogCancel, AlertDialogContent, AlertDialogDescription, AlertDialogFooter, AlertDialogHeader, AlertDialogTitle, AlertDialogTrigger } from "@/components/ui/alert-dialog"
import { Skeleton } from "@/components/ui/skeleton"
import { Badge } from "@/components/ui/badge"
import { Separator } from "@/components/ui/separator"
import { useRun, useCancelRun } from "@/api/hooks"
import { connectRunEvents, type SseStatus } from "@/api/sse"
import { StateBadge } from "@/components/app/StateBadge"
import { ConfigHashChip } from "@/components/app/ConfigHashChip"
import { SseStatusDot } from "@/components/app/SseStatusDot"
import { VerdictCard } from "@/components/app/VerdictCard"
import { fmtCost, fmtAccuracy, fmtDate } from "@/lib/format"
import type { VerdictOut } from "@/api/types"

const TERMINAL = new Set(["done", "failed", "cancelled"])

export function Run() {
  const { runId } = useParams<{ runId: string }>()
  const navigate = useNavigate()
  const { data: run, isLoading } = useRun(runId!)
  const cancelRun = useCancelRun()

  const [sseStatus, setSseStatus] = useState<SseStatus>("closed")
  const [recentVerdicts, setRecentVerdicts] = useState<VerdictOut[]>([])
  const [freshIds, setFreshIds] = useState<Set<string>>(new Set())
  const disconnectRef = useRef<(() => void) | null>(null)

  // Connect SSE while the run is active
  useEffect(() => {
    if (!runId) return
    if (run && TERMINAL.has(run.state)) return

    disconnectRef.current?.()
    const disconnect = connectRunEvents(
      runId,
      (ev) => {
        if (ev.event === "verdict_appended") {
          const v = ev.data.verdict
          setRecentVerdicts((prev) => {
            const next = [v, ...prev].slice(0, 50)
            return next
          })
          setFreshIds((prev) => {
            const next = new Set(prev)
            next.add(v.task_id)
            setTimeout(() => setFreshIds((p) => { const n = new Set(p); n.delete(v.task_id); return n }), 700)
            return next
          })
        }
      },
      setSseStatus
    )
    disconnectRef.current = disconnect
    return () => { disconnect(); setSseStatus("closed") }
  }, [runId, run?.state])

  if (isLoading) return <RunSkeleton />
  if (!run) return null

  const terminal = TERMINAL.has(run.state)
  const pct = run.progress?.percent ?? null

  return (
    <div className="px-8 py-8 flex flex-col gap-6">
      {/* Breadcrumb */}
      <div className="flex items-center gap-1 text-sm text-muted-foreground">
        <button onClick={() => navigate("/runs")} className="hover:text-foreground flex items-center gap-1">
          <ChevronLeft className="size-3.5" />
          Runs
        </button>
        <span>/</span>
        <span className="font-mono text-xs">{run.run_id.slice(0, 16)}…</span>
      </div>

      {/* Hero strip */}
      <div className="flex items-start justify-between gap-4 flex-wrap">
        <div className="flex flex-col gap-2">
          <div className="flex items-center gap-3 flex-wrap">
            <StateBadge state={run.state} />
            {!terminal && <SseStatusDot status={sseStatus} />}
            <ConfigHashChip hash={run.config_hash} />
            {run.official && (
              <Badge variant="default" className="bg-primary text-primary-foreground text-xs">OFFICIAL</Badge>
            )}
          </div>
          <div className="flex items-center gap-3 text-sm text-muted-foreground flex-wrap">
            <span>{run.dataset}</span>
            <Separator orientation="vertical" className="h-4" />
            <span className="font-mono text-xs">{run.cell_id}</span>
            <Separator orientation="vertical" className="h-4" />
            <span>{fmtDate(run.started)}</span>
          </div>
        </div>

        <div className="flex items-center gap-2">
          <Link to={`/runs/${run.run_id}/verdicts`}>
            <Button variant="outline" size="sm" className="gap-1.5">
              <ExternalLink className="size-3.5" data-icon="inline-start" />
              All verdicts
            </Button>
          </Link>
          {!terminal && (
            <AlertDialog>
              <AlertDialogTrigger asChild>
                <Button variant="outline" size="sm" className="text-destructive border-destructive/30 hover:bg-destructive/5 gap-1.5">
                  <Trash2 className="size-3.5" data-icon="inline-start" />
                  Cancel
                </Button>
              </AlertDialogTrigger>
              <AlertDialogContent>
                <AlertDialogHeader>
                  <AlertDialogTitle>Cancel run?</AlertDialogTitle>
                  <AlertDialogDescription>
                    This will stop the run immediately. Completed verdicts are preserved.
                  </AlertDialogDescription>
                </AlertDialogHeader>
                <AlertDialogFooter>
                  <AlertDialogCancel>Keep running</AlertDialogCancel>
                  <AlertDialogAction
                    onClick={() => cancelRun.mutate(run.run_id)}
                    className="bg-destructive hover:bg-destructive/90"
                  >
                    Cancel run
                  </AlertDialogAction>
                </AlertDialogFooter>
              </AlertDialogContent>
            </AlertDialog>
          )}
        </div>
      </div>

      {/* Progress bar */}
      {!terminal && (
        <div className="flex flex-col gap-1.5">
          <div className="flex items-center justify-between text-xs text-muted-foreground">
            <span>{run.progress?.stage ?? "Waiting…"}</span>
            <span>
              {run.progress?.tasks_done !== null && run.progress?.tasks_total
                ? `${run.progress.tasks_done} / ${run.progress.tasks_total}`
                : run.progress?.percent !== null ? `${run.progress?.percent}%` : ""}
            </span>
          </div>
          <Progress value={pct ?? undefined} className="h-1.5" />
        </div>
      )}

      {/* Error block */}
      {run.state === "failed" && run.error && (
        <Alert variant="destructive">
          <AlertDescription>
            <p className="font-medium mb-1">{run.error.kind}</p>
            {run.error.tail && (
              <pre className="text-xs overflow-auto max-h-40 mt-2 font-mono bg-destructive/5 rounded p-2 whitespace-pre-wrap">
                {run.error.tail}
              </pre>
            )}
          </AlertDescription>
        </Alert>
      )}

      {/* Totals */}
      {run.totals && (
        <div className="grid grid-cols-3 gap-4 sm:grid-cols-6">
          {[
            { label: "Correct", value: String(run.totals.correct) },
            { label: "Total", value: String(run.totals.n) },
            { label: "Accuracy", value: fmtAccuracy(run.totals.correct, run.totals.n) },
            { label: "Cost", value: fmtCost(run.totals.cost_usd) },
          ].map(({ label, value }) => (
            <Card key={label} className="card-lift">
              <CardContent className="px-4 py-3">
                <p className="text-xs text-muted-foreground">{label}</p>
                <p className="font-mono text-xl font-semibold tabular-nums mt-0.5">{value}</p>
              </CardContent>
            </Card>
          ))}
        </div>
      )}

      {/* Tabs */}
      <Tabs defaultValue="overview">
        <TabsList>
          <TabsTrigger value="overview">Overview</TabsTrigger>
          <TabsTrigger value="config">Config</TabsTrigger>
        </TabsList>

        <TabsContent value="overview" className="mt-4">
          {recentVerdicts.length === 0 && !terminal && (
            <p className="text-sm text-muted-foreground">Waiting for first verdicts…</p>
          )}
          {recentVerdicts.length === 0 && terminal && run.totals && run.totals.n > 0 && (
            <div className="flex items-center gap-2">
              <p className="text-sm text-muted-foreground">
                Run complete. {run.totals.n} verdicts recorded.
              </p>
              <Link to={`/runs/${run.run_id}/verdicts`}>
                <Button variant="link" size="sm" className="p-0 h-auto">View all →</Button>
              </Link>
            </div>
          )}
          <div className="flex flex-col gap-2 mt-2">
            {recentVerdicts.map((v) => (
              <VerdictCard
                key={v.task_id}
                verdict={v}
                fresh={freshIds.has(v.task_id)}
                onClick={() => navigate(`/runs/${run.run_id}/traces/${v.task_id}`)}
              />
            ))}
          </div>
        </TabsContent>

        <TabsContent value="config" className="mt-4">
          <div className="flex flex-col gap-4">
            <div className="grid grid-cols-2 gap-4">
              <Card>
                <CardHeader className="py-3 px-4">
                  <CardTitle className="text-xs font-medium text-muted-foreground uppercase tracking-wide">Config hash</CardTitle>
                </CardHeader>
                <CardContent className="px-4 pb-4">
                  <ConfigHashChip hash={run.config_hash} className="text-sm" />
                </CardContent>
              </Card>
              <Card>
                <CardHeader className="py-3 px-4">
                  <CardTitle className="text-xs font-medium text-muted-foreground uppercase tracking-wide">Corpus hash</CardTitle>
                </CardHeader>
                <CardContent className="px-4 pb-4">
                  <ConfigHashChip hash={run.corpus_hash || "empty"} className="text-sm" />
                </CardContent>
              </Card>
            </div>
          </div>
        </TabsContent>
      </Tabs>
    </div>
  )
}

function RunSkeleton() {
  return (
    <div className="px-8 py-8 flex flex-col gap-6">
      <Skeleton className="h-4 w-48" />
      <Skeleton className="h-8 w-64" />
      <Skeleton className="h-2 w-full" />
      <div className="grid grid-cols-4 gap-4">
        {Array.from({ length: 4 }).map((_, i) => <Skeleton key={i} className="h-20" />)}
      </div>
    </div>
  )
}
