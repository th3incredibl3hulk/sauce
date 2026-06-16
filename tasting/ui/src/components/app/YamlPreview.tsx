import { useState } from "react"
import { Copy, Check, ChevronDown, ChevronUp } from "lucide-react"
import { cn } from "@/lib/utils"
import { ConfigHashChip } from "./ConfigHashChip"

interface Props {
  yaml: string
  hash?: string
  defaultExpanded?: boolean
  className?: string
}

export function YamlPreview({ yaml, hash, defaultExpanded = true, className }: Props) {
  const [open, setOpen] = useState(defaultExpanded)
  const [copied, setCopied] = useState(false)

  function copy() {
    navigator.clipboard.writeText(yaml)
    setCopied(true)
    setTimeout(() => setCopied(false), 1500)
  }

  return (
    <div className={cn("border border-border overflow-hidden", className)}>
      <div className="flex items-center justify-between px-3 py-2 bg-muted/50 border-b border-border">
        <div className="flex items-center gap-2">
          <span className="text-xs font-medium text-muted-foreground uppercase tracking-wide">Cell YAML</span>
          {hash && <ConfigHashChip hash={hash} />}
        </div>
        <div className="flex items-center gap-1">
          <button
            onClick={copy}
            className="p-1 rounded hover:bg-accent transition-colors"
            title="Copy YAML"
          >
            {copied ? <Check className="size-3.5 text-success" /> : <Copy className="size-3.5 text-muted-foreground" />}
          </button>
          <button
            onClick={() => setOpen((v) => !v)}
            className="p-1 rounded hover:bg-accent transition-colors"
          >
            {open ? <ChevronUp className="size-3.5 text-muted-foreground" /> : <ChevronDown className="size-3.5 text-muted-foreground" />}
          </button>
        </div>
      </div>
      {open && (
        <pre className="p-4 text-xs font-mono leading-relaxed overflow-auto max-h-96 bg-background">
          <code>{yaml}</code>
        </pre>
      )}
    </div>
  )
}
