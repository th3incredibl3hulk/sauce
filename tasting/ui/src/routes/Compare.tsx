import { useParams, useNavigate, Link } from "react-router-dom"
import { ChevronLeft, AlertTriangle, CheckCircle } from "lucide-react"
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs"
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import { Alert, AlertDescription } from "@/components/ui/alert"
import { Badge } from "@/components/ui/badge"
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card"
import { Skeleton } from "@/components/ui/skeleton"
import { cn } from "@/lib/utils"
import { useCompare } from "@/api/hooks"
import {
  BarChart, Bar, XAxis, YAxis, CartesianGrid, Tooltip, Legend, ResponsiveContainer
} from "recharts"

function TaskList({ ids, runId }: { ids: string[]; runId: string; label: string }) {
  if (ids.length === 0) return <p className="text-sm text-muted-foreground">None</p>
  return (
    <div className="flex flex-col gap-1 mt-2">
      {ids.map((id) => (
        <Link
          key={id}
          to={`/runs/${runId}/traces/${id}`}
          className="font-mono text-xs px-2 py-1.5 rounded hover:bg-accent/50 transition-colors text-primary hover:underline"
        >
          {id}
        </Link>
      ))}
    </div>
  )
}

export function Compare() {
  const { runA, runB } = useParams<{ runA: string; runB: string }>()
  const navigate = useNavigate()
  const { data, isLoading } = useCompare(runA!, runB!)

  if (isLoading) {
    return (
      <div className="px-8 py-8 flex flex-col gap-6">
        <Skeleton className="h-4 w-32" />
        <Skeleton className="h-8 w-48" />
        <Skeleton className="h-40 w-full" />
      </div>
    )
  }

  if (!data) return null

  // Build chart data from stratified_diff
  const diffEntries = Object.entries(data.stratified_diff.by_difficulty)
  const chartData = diffEntries.map(([label, v]) => ({
    name: label,
    A: Math.round(v.a_accuracy * 1000) / 10,
    B: Math.round(v.b_accuracy * 1000) / 10,
    delta: Math.round(v.delta * 1000) / 10,
  }))

  const dbData = Object.entries(data.stratified_diff.by_db_id ?? {}).map(([_label, v]) => {
    const lbl = _label.length > 12 ? _label.slice(0, 12) + "…" : _label
    return {
    name: lbl,
    A: Math.round(v.a_accuracy * 1000) / 10,
    B: Math.round(v.b_accuracy * 1000) / 10,
  }})

  return (
    <div className="px-8 py-8 flex flex-col gap-6">
      {/* Breadcrumb */}
      <div className="flex items-center gap-1 text-sm text-muted-foreground">
        <button onClick={() => navigate("/")} className="hover:text-foreground flex items-center gap-1">
          <ChevronLeft className="size-3.5" />
          Leaderboard
        </button>
        <span>/</span>
        <span>Compare</span>
      </div>

      <h2 className="font-heading text-2xl font-semibold tracking-tight">Head-to-Head</h2>

      {/* Comparability banner */}
      {data.directly_comparable ? (
        <Alert className="border-success/20 bg-success/5">
          <CheckCircle className="size-4 text-success" />
          <AlertDescription className="text-success">
            Direct comparison — runs share the same config hash.
          </AlertDescription>
        </Alert>
      ) : (
        <Alert className="border-warning/30 bg-warning/5">
          <AlertTriangle className="size-4 text-warning-foreground" />
          <AlertDescription className="text-warning-foreground">
            Config differs — interpret deltas with care.
          </AlertDescription>
        </Alert>
      )}

      {data.warnings.length > 0 && (
        <div className="flex flex-col gap-2">
          {data.warnings.map((w, i) => (
            <Alert key={i} variant="destructive">
              <AlertDescription>{w}</AlertDescription>
            </Alert>
          ))}
        </div>
      )}

      {/* 1. Config diff */}
      <Card>
        <CardHeader>
          <CardTitle className="text-base">Config diff</CardTitle>
        </CardHeader>
        <CardContent>
          {data.config_diff.length === 0 ? (
            <p className="text-sm text-muted-foreground">Configs are identical.</p>
          ) : (
            <Table>
              <TableHeader>
                <TableRow className="bg-muted/40">
                  <TableHead>Field</TableHead>
                  <TableHead>Run A</TableHead>
                  <TableHead>Run B</TableHead>
                  <TableHead className="text-center">Comparability</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {data.config_diff.map((d) => (
                  <TableRow
                    key={d.field}
                    className={cn(d.affects_comparability && "bg-warning/5")}
                  >
                    <TableCell className="font-mono text-xs">{d.field}</TableCell>
                    <TableCell className="font-mono text-xs text-muted-foreground">{d.a_value}</TableCell>
                    <TableCell className="font-mono text-xs text-muted-foreground">{d.b_value}</TableCell>
                    <TableCell className="text-center">
                      {d.affects_comparability && (
                        <Badge variant="outline" className="text-xs border-warning/40 text-warning-foreground">
                          Affects comparability
                        </Badge>
                      )}
                    </TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          )}
        </CardContent>
      </Card>

      {/* 2. Stratified diff */}
      {(chartData.length > 0 || dbData.length > 0) && (
        <Card>
          <CardHeader>
            <CardTitle className="text-base">Stratified diff</CardTitle>
          </CardHeader>
          <CardContent className="flex flex-col gap-6">
            {chartData.length > 0 && (
              <div>
                <p className="text-xs font-medium text-muted-foreground uppercase tracking-wide mb-3">By difficulty</p>
                <ResponsiveContainer width="100%" height={200}>
                  <BarChart data={chartData} margin={{ left: -20 }}>
                    <CartesianGrid strokeDasharray="3 3" stroke="oklch(0.91 0.008 78)" />
                    <XAxis dataKey="name" tick={{ fontSize: 12 }} />
                    <YAxis tick={{ fontSize: 12 }} domain={[0, 100]} unit="%" />
                    <Tooltip formatter={(v) => `${v}%`} />
                    <Legend wrapperStyle={{ fontSize: 12 }} />
                    <Bar dataKey="A" fill="oklch(0.52 0.15 44)" name={`Run A (${runA?.slice(0, 8)})`} radius={[3, 3, 0, 0]} />
                    <Bar dataKey="B" fill="oklch(0.47 0.07 230)" name={`Run B (${runB?.slice(0, 8)})`} radius={[3, 3, 0, 0]} />
                  </BarChart>
                </ResponsiveContainer>
              </div>
            )}
            {dbData.length > 0 && (
              <div>
                <p className="text-xs font-medium text-muted-foreground uppercase tracking-wide mb-3">By benchmark</p>
                <ResponsiveContainer width="100%" height={Math.max(160, dbData.length * 30)}>
                  <BarChart data={dbData} layout="vertical" margin={{ left: 40 }}>
                    <CartesianGrid strokeDasharray="3 3" />
                    <XAxis type="number" domain={[0, 100]} unit="%" tick={{ fontSize: 11 }} />
                    <YAxis type="category" dataKey="name" tick={{ fontSize: 11 }} width={90} />
                    <Tooltip formatter={(v) => `${v}%`} />
                    <Legend wrapperStyle={{ fontSize: 12 }} />
                    <Bar dataKey="A" fill="oklch(0.52 0.15 44)" name="Run A" radius={[0, 3, 3, 0]} />
                    <Bar dataKey="B" fill="oklch(0.47 0.07 230)" name="Run B" radius={[0, 3, 3, 0]} />
                  </BarChart>
                </ResponsiveContainer>
              </div>
            )}
          </CardContent>
        </Card>
      )}

      {/* 3. Per-task diff */}
      <Card>
        <CardHeader>
          <CardTitle className="text-base">Per-task diff</CardTitle>
        </CardHeader>
        <CardContent>
          <Tabs defaultValue="a_wins">
            <TabsList>
              <TabsTrigger value="a_wins">A won ({data.per_task_diff.a_correct_b_wrong.length})</TabsTrigger>
              <TabsTrigger value="b_wins">B won ({data.per_task_diff.b_correct_a_wrong.length})</TabsTrigger>
              <TabsTrigger value="both_correct">Both correct ({data.per_task_diff.both_correct.length})</TabsTrigger>
              <TabsTrigger value="both_wrong">Both wrong ({data.per_task_diff.both_wrong.length})</TabsTrigger>
            </TabsList>
            <TabsContent value="a_wins">
              <TaskList ids={data.per_task_diff.a_correct_b_wrong} runId={runA!} label="A won" />
            </TabsContent>
            <TabsContent value="b_wins">
              <TaskList ids={data.per_task_diff.b_correct_a_wrong} runId={runB!} label="B won" />
            </TabsContent>
            <TabsContent value="both_correct">
              <TaskList ids={data.per_task_diff.both_correct} runId={runA!} label="Both correct" />
            </TabsContent>
            <TabsContent value="both_wrong">
              <TaskList ids={data.per_task_diff.both_wrong} runId={runA!} label="Both wrong" />
            </TabsContent>
          </Tabs>
        </CardContent>
      </Card>
    </div>
  )
}
