import { cn } from "@/lib/utils"
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip"
import { useHealth } from "@/api/hooks"

export function HealthDot() {
  const { data, isError, isPending } = useHealth()

  const ok = !isError && data?.status === "ok"
  const label = isPending ? "Checking service…" : ok ? "Service healthy" : "Service unreachable"

  return (
    <Tooltip>
      <TooltipTrigger asChild>
        <div className="flex items-center gap-1.5 cursor-default select-none">
          <span
            className={cn(
              "size-2 rounded-full",
              isPending && "bg-muted-foreground/50 animate-pulse",
              !isPending && ok && "bg-success",
              !isPending && !ok && "bg-destructive"
            )}
          />
          <span className="text-xs text-muted-foreground hidden sm:block">
            {ok ? ":8765" : "offline"}
          </span>
        </div>
      </TooltipTrigger>
      <TooltipContent>{label}</TooltipContent>
    </Tooltip>
  )
}
