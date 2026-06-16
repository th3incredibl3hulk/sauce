import type { ProjectWarning, WarningLevel } from "../lib/types";
import { useDeleteWarning } from "../lib/queries";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";

export const LEVEL_META: Record<
  WarningLevel,
  { label: string; icon: string; className: string; dotClassName: string }
> = {
  error: {
    label: "Error",
    icon: "!",
    className: "border-red-300 bg-red-50 text-red-700",
    dotClassName: "bg-red-500",
  },
  warning: {
    label: "Warning",
    icon: "▲",
    className: "border-amber-300 bg-amber-50 text-amber-700",
    dotClassName: "bg-amber-500",
  },
  info: {
    label: "Info",
    icon: "i",
    className: "border-blue-300 bg-blue-50 text-blue-700",
    dotClassName: "bg-blue-500",
  },
};

// Highest-severity level among a set of warnings, or null if empty.
export function highestLevel(
  warnings: { level: WarningLevel }[]
): WarningLevel | null {
  if (warnings.some((w) => w.level === "error")) return "error";
  if (warnings.some((w) => w.level === "warning")) return "warning";
  if (warnings.some((w) => w.level === "info")) return "info";
  return null;
}

export function LevelIcon({ level }: { level: WarningLevel }) {
  const m = LEVEL_META[level];
  return (
    <span
      className={
        "inline-flex h-5 w-5 items-center justify-center rounded-full border text-[11px] font-bold " +
        m.className
      }
      aria-label={m.label}
    >
      {m.icon}
    </span>
  );
}

// Small count pill — color matches the highest severity in the set.
export function WarningCountBadge({
  warnings,
}: {
  warnings: { level: WarningLevel }[];
}) {
  const top = highestLevel(warnings);
  if (!top) return null;
  const m = LEVEL_META[top];
  return (
    <span
      title={`${warnings.length} ${warnings.length === 1 ? "warning" : "warnings"}`}
      className={
        "inline-flex items-center gap-1 rounded-full border px-1.5 py-0 text-[10px] font-medium " +
        m.className
      }
    >
      <span className={"h-1.5 w-1.5 rounded-full " + m.dotClassName} />
      {warnings.length}
    </span>
  );
}

export function WarningCard({
  projectId,
  warning,
  targetLabel,
  showTargetTypeBadge = true,
}: {
  projectId: string;
  warning: ProjectWarning;
  targetLabel?: string;
  showTargetTypeBadge?: boolean;
}) {
  const del = useDeleteWarning(projectId);
  const m = LEVEL_META[warning.level];
  return (
    <div className="rounded-md border p-3 space-y-1.5">
      <div className="flex items-center gap-2">
        <LevelIcon level={warning.level} />
        <span className="font-medium text-sm">{m.label}</span>
        {warning.lineNumber != null && (
          <span className="text-xs text-muted-foreground">
            Line {warning.lineNumber}
          </span>
        )}
        {showTargetTypeBadge && (
          <Badge variant="outline" className="ml-auto text-[10px]">
            {warning.targetType}
          </Badge>
        )}
      </div>
      <div className="text-sm">{warning.message}</div>
      <div className="flex items-center justify-between gap-2 pt-1">
        <div className="text-xs text-muted-foreground truncate">
          <span className="font-medium">{warning.category}</span>
          {targetLabel && (
            <>
              <span className="mx-1.5">·</span>
              <span className="truncate">{targetLabel}</span>
            </>
          )}
        </div>
        <Button
          size="sm"
          variant="ghost"
          disabled={del.isPending}
          onClick={() => {
            if (confirm("Delete this warning?")) del.mutate(warning.id);
          }}
        >
          Delete
        </Button>
      </div>
    </div>
  );
}
