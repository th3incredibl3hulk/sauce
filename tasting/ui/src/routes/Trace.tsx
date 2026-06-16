import { useParams, useNavigate } from "react-router-dom"
import { ChevronLeft } from "lucide-react"
import { Skeleton } from "@/components/ui/skeleton"
import { Empty, EmptyHeader, EmptyTitle, EmptyDescription } from "@/components/ui/empty"
import { useTrace } from "@/api/hooks"
import { TraceTimeline } from "@/components/app/TraceTimeline"

export function Trace() {
  const { runId, taskId } = useParams<{ runId: string; taskId: string }>()
  const navigate = useNavigate()
  const { data, isLoading, error } = useTrace(runId!, taskId!)
  const is413 = error?.message?.includes("413")

  return (
    <div className="flex flex-col h-screen overflow-hidden">
      {/* Header */}
      <div className="px-8 py-4 border-b border-border flex items-center gap-2 shrink-0">
        <button
          onClick={() => navigate(`/runs/${runId}/verdicts`)}
          className="text-sm text-muted-foreground hover:text-foreground flex items-center gap-1"
        >
          <ChevronLeft className="size-3.5" />
          Verdicts
        </button>
        <span className="text-muted-foreground">/</span>
        <span className="font-mono text-xs">{taskId}</span>
      </div>

      {/* Body */}
      <div className="flex-1 overflow-hidden px-8 py-6">
        {isLoading && (
          <div className="flex flex-col gap-2">
            {Array.from({ length: 10 }).map((_, i) => (
              <Skeleton key={i} className="h-10" />
            ))}
          </div>
        )}

        {is413 && (
          <Empty><EmptyHeader><EmptyTitle>Trace too large</EmptyTitle><EmptyDescription>This trace exceeds 10 MB. Paging support is planned for v0.1.</EmptyDescription></EmptyHeader></Empty>
        )}

        {!isLoading && !is413 && data && (
          <TraceTimeline
            events={data}
            className="h-full"
          />
        )}

        {!isLoading && !is413 && !data && (
          <Empty><EmptyHeader><EmptyTitle>No trace found</EmptyTitle><EmptyDescription>This task may not have a trace yet.</EmptyDescription></EmptyHeader></Empty>
        )}
      </div>
    </div>
  )
}
