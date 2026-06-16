import { useEffect, useState } from "react";
import type { ProjectDetail } from "../lib/types";
import {
  useAdminMcpTools,
  useSuggestAdminMcpInstructions,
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

const DEFAULT_ADMIN_INSTRUCTIONS =
  "Admin server for a single ontotest project: mutate its knowledge base by adding, listing, editing, or deleting files. Use when the user is curating or iterating on the project's documentation. Do NOT use for Q&A or retrieval — that's the separate user MCP server (`search_context`).";

function AdminInstructionsDialog({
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
  const suggest = useSuggestAdminMcpInstructions(projectId);
  const [draft, setDraft] = useState(current ?? "");

  useEffect(() => {
    if (open) setDraft(current ?? "");
  }, [open, current]);

  const trimmed = draft.trim();
  const hasOverride = trimmed.length > 0;
  const effective = hasOverride ? draft : DEFAULT_ADMIN_INSTRUCTIONS;
  const dirty = (current ?? "") !== draft;

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-2xl">
        <DialogHeader>
          <DialogTitle>Admin MCP instructions</DialogTitle>
          <DialogDescription>
            Top-level hint sent to clients of the <strong>admin</strong> MCP
            server on <code>initialize</code>. This server mutates KB content
            (add / list / edit / delete files) — the instructions should make
            the admin/write intent unmistakable.
          </DialogDescription>
        </DialogHeader>

        <div className="space-y-3">
          <Textarea
            value={draft}
            onChange={(e) => setDraft(e.target.value)}
            placeholder="Leave empty to fall back to the default admin instructions."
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
              {suggest.isPending ? "Drafting…" : "Suggest with AI (admin)"}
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
              Effective (sent to admin MCP clients)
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
                { adminMcpInstructions: hasOverride ? draft : null },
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

export function ProjectAdminMcpPanel({ project }: { project: ProjectDetail }) {
  const { data: tools, isLoading } = useAdminMcpTools(project.id);
  const update = useUpdateProject(project.id);
  const [copied, setCopied] = useState(false);
  const [instructionsOpen, setInstructionsOpen] = useState(false);
  const [open, setOpen] = useState(false);
  const hasOverride = (project.adminMcpInstructions ?? "").trim().length > 0;
  const effective = hasOverride
    ? (project.adminMcpInstructions as string)
    : DEFAULT_ADMIN_INSTRUCTIONS;
  const url = `${window.location.origin.replace(":5173", ":3000")}/mcp/${project.id}/admin`;

  return (
    <Card>
      <CardHeader
        className="cursor-pointer select-none flex flex-row items-center justify-between space-y-0 gap-4"
        onClick={() => setOpen((o) => !o)}
      >
        <CardTitle className="text-base">Admin MCP server</CardTitle>
        <div className="flex items-center gap-2">
          <Badge variant={project.adminMcpActive ? "default" : "secondary"}>
            {project.adminMcpActive ? "Enabled" : "Disabled"}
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
                {project.adminMcpActive
                  ? "Accepting KB-mutation tool calls"
                  : "tools/call is rejected until re-enabled"}
              </div>
            </div>
            <Switch
              checked={project.adminMcpActive}
              disabled={update.isPending}
              onCheckedChange={(checked: boolean) =>
                update.mutate({ adminMcpActive: checked })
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
                No admin tools exposed.
              </div>
            ) : (
              <ul className="space-y-2">
                {tools.map((tool) => (
                  <li
                    key={tool.name}
                    className="rounded-md border p-3 text-sm"
                  >
                    <code className="font-mono text-xs font-semibold">
                      {tool.name}
                    </code>
                    <p className="text-xs text-muted-foreground mt-1">
                      {tool.description}
                    </p>
                  </li>
                ))}
              </ul>
            )}
          </div>
        </CardContent>
      )}

      <AdminInstructionsDialog
        projectId={project.id}
        current={project.adminMcpInstructions}
        open={instructionsOpen}
        onOpenChange={setInstructionsOpen}
      />
    </Card>
  );
}
