import { useEffect, useState } from "react";
import type { ProjectDetail } from "../lib/types";
import {
  useMcpTools,
  useSuggestMcpInstructions,
  useUpdateProject,
} from "../lib/queries";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Switch } from "@/components/ui/switch";
import { Textarea } from "@/components/ui/textarea";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { ChevronDownIcon, PencilIcon, SparklesIcon } from "lucide-react";

const DEFAULT_INSTRUCTIONS =
  "Knowledge and curated facts for a single ontotest project. Use these tools to answer questions about the project's linked documents and its plain-English facts. Default to `search_context` for any question about what the project contains or knows; use `suggest_fact` only when the user explicitly wants to record a new assertion.";

function InstructionsDialog({
  projectId,
  current,
  open,
  onOpenChange,
}: {
  projectId: string;
  current: string | null;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const update = useUpdateProject(projectId);
  const suggest = useSuggestMcpInstructions(projectId);
  const [draft, setDraft] = useState(current ?? "");

  useEffect(() => {
    if (open) setDraft(current ?? "");
  }, [open, current]);

  const trimmed = draft.trim();
  const hasOverride = trimmed.length > 0;
  const effective = hasOverride ? draft : DEFAULT_INSTRUCTIONS;
  const dirty = (current ?? "") !== draft;

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-2xl">
        <DialogHeader>
          <DialogTitle>MCP instructions</DialogTitle>
          <DialogDescription>
            Top-level hint sent to MCP clients on <code>initialize</code>. Helps
            the client decide whether this server is relevant and which tool to
            reach for first.
          </DialogDescription>
        </DialogHeader>

        <div className="space-y-3">
          <Textarea
            value={draft}
            onChange={(e) => setDraft(e.target.value)}
            placeholder="Leave empty to fall back to the default instructions."
            rows={6}
            className="font-mono text-xs"
            autoFocus
          />
          <div className="flex items-center gap-2">
            <Button
              size="sm"
              variant="outline"
              disabled={suggest.isPending}
              onClick={() =>
                suggest.mutate(undefined, {
                  onSuccess: (data) => setDraft(data.instructions),
                })
              }
            >
              <SparklesIcon className="h-3.5 w-3.5 mr-1.5" />
              {suggest.isPending ? "Drafting…" : "Suggest with AI"}
            </Button>
            <Button
              size="sm"
              variant="ghost"
              disabled={!dirty || update.isPending}
              onClick={() => setDraft(current ?? "")}
            >
              Reset
            </Button>
            {suggest.isError && (
              <span className="text-xs text-destructive truncate">
                {(suggest.error as Error).message}
              </span>
            )}
          </div>

          <div className="rounded-md border bg-muted/40 p-3">
            <div className="text-[10px] uppercase tracking-wide text-muted-foreground mb-1">
              Effective (sent to MCP clients)
            </div>
            <div className="text-xs whitespace-pre-wrap">{effective}</div>
          </div>
        </div>

        <DialogFooter>
          <Button
            variant="outline"
            onClick={() => onOpenChange(false)}
            disabled={update.isPending}
          >
            Cancel
          </Button>
          <Button
            disabled={!dirty || update.isPending}
            onClick={() =>
              update.mutate(
                { mcpInstructions: hasOverride ? draft : null },
                { onSuccess: () => onOpenChange(false) }
              )
            }
          >
            {update.isPending ? "Saving…" : "Save"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

export function ProjectMcpPanel({ project }: { project: ProjectDetail }) {
  const { data: tools, isLoading } = useMcpTools(project.id);
  const update = useUpdateProject(project.id);
  const [copied, setCopied] = useState(false);
  const [instructionsOpen, setInstructionsOpen] = useState(false);
  const [open, setOpen] = useState(true);
  const hasOverride = (project.mcpInstructions ?? "").trim().length > 0;
  const effective = hasOverride
    ? (project.mcpInstructions as string)
    : DEFAULT_INSTRUCTIONS;
  const url = `${window.location.origin.replace(":5173", ":3000")}/mcp/${project.id}`;

  return (
    <Card>
      <CardHeader
        className="cursor-pointer select-none flex flex-row items-center justify-between space-y-0 gap-4"
        onClick={() => setOpen((o) => !o)}
      >
        <CardTitle className="text-base">MCP server</CardTitle>
        <div className="flex items-center gap-2">
          <Badge variant={project.mcpActive ? "default" : "secondary"}>
            {project.mcpActive ? "Enabled" : "Disabled"}
          </Badge>
          <ChevronDownIcon
            className={`h-4 w-4 text-muted-foreground transition-transform ${
              open ? "rotate-180" : ""
            }`}
          />
        </div>
      </CardHeader>
      {open && (
        <CardContent className="space-y-4">
          <div className="flex items-center justify-between rounded-md border bg-muted/40 px-3 py-2">
            <div>
              <div className="text-xs font-medium">Status</div>
              <div className="text-[11px] text-muted-foreground">
                {project.mcpActive
                  ? "Accepting tool calls"
                  : "tools/call is rejected until re-enabled"}
              </div>
            </div>
            <Switch
              checked={project.mcpActive}
              disabled={update.isPending}
              onCheckedChange={(checked: boolean) =>
                update.mutate({ mcpActive: checked })
              }
            />
          </div>

          <div>
            <div className="text-xs font-medium text-muted-foreground mb-1">
              Endpoint
            </div>
            <div className="flex items-center gap-2 rounded-md border bg-muted/40 px-3 py-2 text-xs">
              <code className="flex-1 font-mono break-all">{url}</code>
              <Button
                size="sm"
                variant="outline"
                onClick={async () => {
                  await navigator.clipboard.writeText(url);
                  setCopied(true);
                  setTimeout(() => setCopied(false), 1500);
                }}
              >
                {copied ? "Copied" : "Copy"}
              </Button>
            </div>
          </div>

          <div>
            <div className="flex items-center justify-between mb-1">
              <span className="text-xs font-medium text-muted-foreground">
                Instructions
              </span>
              <Button
                size="sm"
                variant="ghost"
                onClick={() => setInstructionsOpen(true)}
              >
                <PencilIcon className="h-3.5 w-3.5 mr-1.5" />
                Edit
              </Button>
            </div>
            <p className="text-xs text-muted-foreground whitespace-pre-wrap line-clamp-3">
              {effective}
            </p>
          </div>

          <div>
            <div className="text-xs font-medium text-muted-foreground mb-2">
              Tools
            </div>
            {isLoading ? (
              <div className="text-xs text-muted-foreground">Loading…</div>
            ) : !tools || tools.length === 0 ? (
              <div className="text-xs text-muted-foreground italic">
                No tools exposed.
              </div>
            ) : (
              <ul className="space-y-2">
                {tools.map((tool) => (
                  <li
                    key={tool.name}
                    className="rounded-md border p-3 text-sm flex items-start justify-between gap-3"
                  >
                    <div className="min-w-0">
                      <code className="font-mono text-xs font-semibold">
                        {tool.name}
                      </code>
                      <p className="text-xs text-muted-foreground mt-1">
                        {tool.description}
                      </p>
                    </div>
                    <Switch
                      checked={tool.enabled}
                      disabled={update.isPending}
                      onCheckedChange={(checked: boolean) => {
                        const next = checked
                          ? [...new Set([...project.enabledTools, tool.name])]
                          : project.enabledTools.filter((n) => n !== tool.name);
                        update.mutate({ enabledTools: next });
                      }}
                    />
                  </li>
                ))}
              </ul>
            )}
          </div>
        </CardContent>
      )}

      <InstructionsDialog
        projectId={project.id}
        current={project.mcpInstructions}
        open={instructionsOpen}
        onOpenChange={setInstructionsOpen}
      />
    </Card>
  );
}
