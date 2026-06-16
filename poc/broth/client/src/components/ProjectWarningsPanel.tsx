import { useMemo, useState } from "react";
import type {
  ProjectDetail,
  ProjectWarning,
  WarningLevel,
  WarningTargetType,
} from "../lib/types";
import {
  useAddWarning,
  useWarnings,
  useFacts,
} from "../lib/queries";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogDescription,
  DialogFooter,
} from "@/components/ui/dialog";
import { WarningCard } from "./warnings-ui";

type LevelFilter = "all" | WarningLevel;
type TargetFilter = "all" | WarningTargetType;

function AddWarningDialog({
  project,
  open,
  onOpenChange,
}: {
  project: ProjectDetail;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const add = useAddWarning(project.id);
  const { data: facts } = useFacts(project.id);

  const [targetType, setTargetType] = useState<WarningTargetType>("fact");
  const [targetId, setTargetId] = useState("");
  const [level, setLevel] = useState<WarningLevel>("warning");
  const [category, setCategory] = useState("Duplication");
  const [message, setMessage] = useState("");
  const [lineNumber, setLineNumber] = useState("");

  const targetOptions = useMemo(() => {
    if (targetType === "fact") {
      return (facts ?? []).map((f) => ({
        id: f.id,
        label: f.text.length > 80 ? f.text.slice(0, 80) + "…" : f.text,
      }));
    }
    return project.kbItems.map((k) => ({
      id: k.documentId,
      label: k.originalName,
    }));
  }, [targetType, facts, project.kbItems]);

  const canSubmit =
    !!targetId && !!category.trim() && !!message.trim() && !add.isPending;

  function handleSubmit(e: React.FormEvent) {
    e.preventDefault();
    if (!canSubmit) return;
    const line = lineNumber.trim() ? Number.parseInt(lineNumber, 10) : null;
    add.mutate(
      {
        targetType,
        targetId,
        level,
        category: category.trim(),
        message: message.trim(),
        lineNumber: line != null && Number.isFinite(line) ? line : null,
      },
      {
        onSuccess: () => {
          setMessage("");
          setLineNumber("");
          setTargetId("");
          onOpenChange(false);
        },
      }
    );
  }

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-lg">
        <DialogHeader>
          <DialogTitle>New warning</DialogTitle>
          <DialogDescription>
            Attach an error, warning, or info note to a fact or source document.
          </DialogDescription>
        </DialogHeader>
        <form className="space-y-3" onSubmit={handleSubmit}>
          <div className="grid grid-cols-1 gap-2 sm:grid-cols-4">
            <label className="text-xs space-y-1">
              <span className="text-muted-foreground">Target</span>
              <select
                className="w-full rounded border px-2 py-1 text-sm"
                value={targetType}
                onChange={(e) => {
                  setTargetType(e.target.value as WarningTargetType);
                  setTargetId("");
                }}
              >
                <option value="fact">Fact</option>
                <option value="document">Source</option>
              </select>
            </label>
            <label className="text-xs space-y-1 sm:col-span-3">
              <span className="text-muted-foreground">
                {targetType === "fact" ? "Fact" : "Source document"}
              </span>
              <select
                className="w-full rounded border px-2 py-1 text-sm"
                value={targetId}
                onChange={(e) => setTargetId(e.target.value)}
              >
                <option value="">— select —</option>
                {targetOptions.map((o) => (
                  <option key={o.id} value={o.id}>
                    {o.label}
                  </option>
                ))}
              </select>
            </label>
          </div>
          <div className="grid grid-cols-1 gap-2 sm:grid-cols-4">
            <label className="text-xs space-y-1">
              <span className="text-muted-foreground">Level</span>
              <select
                className="w-full rounded border px-2 py-1 text-sm"
                value={level}
                onChange={(e) => setLevel(e.target.value as WarningLevel)}
              >
                <option value="error">Error</option>
                <option value="warning">Warning</option>
                <option value="info">Info</option>
              </select>
            </label>
            <label className="text-xs space-y-1 sm:col-span-2">
              <span className="text-muted-foreground">Category</span>
              <Input
                value={category}
                onChange={(e) => setCategory(e.target.value)}
                placeholder="Duplication, Ontology misalignment, Quality…"
              />
            </label>
            <label className="text-xs space-y-1">
              <span className="text-muted-foreground">Line (optional)</span>
              <Input
                inputMode="numeric"
                value={lineNumber}
                onChange={(e) =>
                  setLineNumber(e.target.value.replace(/[^0-9]/g, ""))
                }
                placeholder="e.g. 27"
              />
            </label>
          </div>
          <Textarea
            rows={3}
            value={message}
            onChange={(e) => setMessage(e.target.value)}
            placeholder="Message, e.g. 'This definition conflicts with the domain-level rule'"
          />
          <DialogFooter>
            <Button
              type="button"
              variant="outline"
              onClick={() => onOpenChange(false)}
            >
              Cancel
            </Button>
            <Button type="submit" disabled={!canSubmit}>
              {add.isPending ? "Adding…" : "Add warning"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

export function ProjectWarningsPanel({ project }: { project: ProjectDetail }) {
  const { data: warnings, isLoading } = useWarnings(project.id);
  const { data: facts } = useFacts(project.id);

  const [levelFilter, setLevelFilter] = useState<LevelFilter>("all");
  const [targetFilter, setTargetFilter] = useState<TargetFilter>("all");
  const [addOpen, setAddOpen] = useState(false);

  const labelFor = useMemo(() => {
    const factById = new Map((facts ?? []).map((f) => [f.id, f.text]));
    const docById = new Map(
      project.kbItems.map((k) => [k.documentId, k.originalName])
    );
    return (w: ProjectWarning) => {
      const raw =
        w.targetType === "fact"
          ? factById.get(w.targetId)
          : docById.get(w.targetId);
      const label = raw ?? "(deleted target)";
      return label.length > 120 ? label.slice(0, 120) + "…" : label;
    };
  }, [facts, project.kbItems]);

  const visible = useMemo(() => {
    if (!warnings) return [];
    return warnings.filter((w) => {
      if (levelFilter !== "all" && w.level !== levelFilter) return false;
      if (targetFilter !== "all" && w.targetType !== targetFilter) return false;
      return true;
    });
  }, [warnings, levelFilter, targetFilter]);

  const totalVisibleUniverse = warnings?.length ?? 0;

  return (
    <Card>
      <CardHeader>
        <CardTitle className="text-base">
          Warnings{warnings ? ` (${totalVisibleUniverse})` : ""}
        </CardTitle>
        <p className="text-xs text-muted-foreground mt-1">
          Errors, warnings, and info notes attached to facts or source
          documents. Categories like "Duplication" or "Ontology misalignment"
          are free-form. No agent generates these yet — only the UI does.
        </p>
      </CardHeader>
      <CardContent className="space-y-4">
        <AddWarningDialog
          project={project}
          open={addOpen}
          onOpenChange={setAddOpen}
        />

        <div className="flex flex-wrap items-center gap-3 text-xs">
          <Button size="sm" onClick={() => setAddOpen(true)}>
            New warning
          </Button>
          <div className="flex items-center gap-2">
            <span className="text-muted-foreground">Level:</span>
            {(["all", "error", "warning", "info"] as const).map((f) => (
              <button
                key={f}
                type="button"
                className={
                  "rounded border px-2 py-0.5 " +
                  (levelFilter === f ? "bg-primary text-primary-foreground" : "")
                }
                onClick={() => setLevelFilter(f)}
              >
                {f}
              </button>
            ))}
          </div>
          <div className="flex items-center gap-2">
            <span className="text-muted-foreground">Target:</span>
            {(["all", "fact", "document"] as const).map((f) => (
              <button
                key={f}
                type="button"
                className={
                  "rounded border px-2 py-0.5 " +
                  (targetFilter === f ? "bg-primary text-primary-foreground" : "")
                }
                onClick={() => setTargetFilter(f)}
              >
                {f}
              </button>
            ))}
          </div>
          {warnings && (
            <span className="text-muted-foreground ml-auto">
              {visible.length} of {totalVisibleUniverse}
            </span>
          )}
        </div>

        {isLoading ? (
          <div className="text-xs text-muted-foreground">Loading…</div>
        ) : !warnings || totalVisibleUniverse === 0 ? (
          <div className="rounded border border-dashed p-6 text-center text-sm text-muted-foreground">
            No warnings yet.
          </div>
        ) : visible.length === 0 ? (
          <div className="rounded border border-dashed p-6 text-center text-sm text-muted-foreground">
            No warnings match the current filters.
          </div>
        ) : (
          <div className="space-y-2">
            {visible.map((w) => (
              <WarningCard
                key={w.id}
                projectId={project.id}
                warning={w}
                targetLabel={labelFor(w)}
              />
            ))}
          </div>
        )}
      </CardContent>
    </Card>
  );
}
