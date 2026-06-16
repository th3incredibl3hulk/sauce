import { useState } from "react"
import { Copy, Check } from "lucide-react"
import { cn } from "@/lib/utils"
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip"

interface Props {
  hash: string
  comparable?: boolean
  className?: string
}

export function ConfigHashChip({ hash, comparable, className }: Props) {
  const [copied, setCopied] = useState(false)

  function copy() {
    navigator.clipboard.writeText(hash)
    setCopied(true)
    setTimeout(() => setCopied(false), 1500)
  }

  return (
    <Tooltip>
      <TooltipTrigger asChild>
        <button
          onClick={copy}
          className={cn(
            "inline-flex items-center gap-1.5 rounded px-2 py-0.5 font-mono text-xs",
            "border border-border bg-muted/50 hover:bg-muted transition-colors",
            comparable && "ring-1 ring-primary/30 bg-primary/5",
            className
          )}
        >
          <span className="select-all">{hash.slice(0, 8)}</span>
          {copied ? (
            <Check className="size-3 text-success" />
          ) : (
            <Copy className="size-3 text-muted-foreground" />
          )}
        </button>
      </TooltipTrigger>
      <TooltipContent side="top" className="font-mono text-xs max-w-sm break-all">
        {hash}
        {comparable && (
          <p className="text-primary mt-1 font-sans font-medium">Directly comparable run</p>
        )}
      </TooltipContent>
    </Tooltip>
  )
}
