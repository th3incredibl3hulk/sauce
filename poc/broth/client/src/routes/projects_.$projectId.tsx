import { createFileRoute, useNavigate } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import {
  useProject,
  useDeleteProject,
  useProjectSearch,
  useFacts,
  useMcpLogs,
  useUpdateProject,
} from "../lib/queries";
import type { ProjectDetail } from "../lib/types";
import { ProjectKbPanel } from "../components/ProjectKbPanel";
import { ProjectVersionsPanel } from "../components/ProjectVersionsPanel";
import { ProjectOntologyPanel } from "../components/ProjectOntologyPanel";
import { ProjectMcpPanel } from "../components/ProjectMcpPanel";
import { ProjectAdminMcpPanel } from "../components/ProjectAdminMcpPanel";
import { ProjectFactsPanel } from "../components/ProjectFactsPanel";
import { ProjectWarningsPanel } from "../components/ProjectWarningsPanel";
import { ProjectHistoryPanel } from "../components/ProjectHistoryPanel";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { Tabs, TabsList, TabsTrigger, TabsContent } from "@/components/ui/tabs";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { MoreHorizontal } from "lucide-react";

declare const __WARNINGS_FF__: boolean;
declare const __ONTOLOGIES_FF__: boolean;

export const Route = createFileRoute("/projects_/$projectId")({
  component: ProjectDetailPage,
});


function SearchTester({ projectId }: { projectId: string }) {
  const search = useProjectSearch(projectId);
  const [q, setQ] = useState("");
  return (
    <Card>
      <CardHeader>
        <CardTitle className="text-base">Test search</CardTitle>
      </CardHeader>
      <CardContent className="space-y-3">
        <form
          className="flex gap-2"
          onSubmit={(e) => {
            e.preventDefault();
            if (q.trim()) search.mutate({ query: q.trim() });
          }}
        >
          <Input
            value={q}
            onChange={(e) => setQ(e.target.value)}
            placeholder="Search query…"
          />
          <Button type="submit" disabled={search.isPending}>
            {search.isPending ? "Searching…" : "Search"}
          </Button>
        </form>
        {search.data && (
          <div className="space-y-3 text-sm">
            <div>
              <div className="font-medium mb-1">
                Knowledge base ({search.data.kb.length})
              </div>
              {search.data.kb.length === 0 ? (
                <div className="text-muted-foreground italic text-xs">No matches</div>
              ) : (
                <ul className="space-y-2">
                  {search.data.kb.map((h) => (
                    <li key={`${h.documentId}-${h.snippet}`} className="rounded border p-2">
                      <div className="text-xs text-muted-foreground">
                        {h.folderPath ? `${h.folderPath}/` : ""}
                        {h.name} · score {h.score.toFixed(3)}
                      </div>
                      <div
                        className="text-xs mt-1"
                        dangerouslySetInnerHTML={{
                          __html: h.snippet
                            .replaceAll("<<", "<mark>")
                            .replaceAll(">>", "</mark>"),
                        }}
                      />
                    </li>
                  ))}
                </ul>
              )}
            </div>
            <div>
              <div className="font-medium mb-1">
                Facts ({search.data.facts?.length ?? 0})
              </div>
              {!search.data.facts || search.data.facts.length === 0 ? (
                <div className="text-muted-foreground italic text-xs">No matches</div>
              ) : (
                <ul className="space-y-2">
                  {search.data.facts.map((h) => (
                    <li key={h.factId} className="rounded border p-2">
                      <div className="text-xs text-muted-foreground">
                        fact · score {h.score.toFixed(3)}
                      </div>
                      <div
                        className="text-xs mt-1"
                        dangerouslySetInnerHTML={{
                          __html: h.snippet
                            .replaceAll("<<", "<mark>")
                            .replaceAll(">>", "</mark>"),
                        }}
                      />
                    </li>
                  ))}
                </ul>
              )}
            </div>
            {search.data.ontology && (
              <div>
                <div className="font-medium mb-1">
                  Ontology ({search.data.ontology.length})
                </div>
                {search.data.ontology.length === 0 ? (
                  <div className="text-muted-foreground italic text-xs">No matches</div>
                ) : (
                  <ul className="space-y-2">
                    {search.data.ontology.map((h, i) => (
                      <li key={i} className="rounded border p-2">
                        <div className="text-xs text-muted-foreground">
                          {h.pipeline} · score {h.score.toFixed(3)}
                        </div>
                        <div
                          className="text-xs mt-1 font-mono"
                          dangerouslySetInnerHTML={{
                            __html: h.snippet
                              .replaceAll("<<", "<mark>")
                              .replaceAll(">>", "</mark>"),
                          }}
                        />
                      </li>
                    ))}
                  </ul>
                )}
              </div>
            )}
          </div>
        )}
      </CardContent>
    </Card>
  );
}

function StatCard({ label, value }: { label: string; value: number | string }) {
  return (
    <Card>
      <CardHeader className="pb-2">
        <CardTitle className="text-sm font-medium text-muted-foreground">
          {label}
        </CardTitle>
      </CardHeader>
      <CardContent>
        <div className="text-3xl font-semibold tracking-tight">{value}</div>
      </CardContent>
    </Card>
  );
}

function ProjectGeneralPanel({ project }: { project: ProjectDetail }) {
  const { data: facts } = useFacts(project.id);
  const { data: logs } = useMcpLogs(project.id);
  return (
    <div className="grid gap-4 grid-cols-1 sm:grid-cols-3">
      <StatCard label="Source documents" value={project.kbItems.length} />
      <StatCard label="Facts" value={facts?.length ?? 0} />
      <StatCard label="MCP queries" value={logs?.length ?? 0} />
    </div>
  );
}

function ProjectDescriptionEditor({
  project,
  editing,
  onStop,
}: {
  project: ProjectDetail;
  editing: boolean;
  onStop: () => void;
}) {
  const update = useUpdateProject(project.id);
  const [draft, setDraft] = useState(project.description ?? "");
  useEffect(() => {
    if (editing) setDraft(project.description ?? "");
  }, [editing, project.description]);

  if (!editing) {
    return project.description ? (
      <p className="mt-1 text-sm text-muted-foreground">
        {project.description}
      </p>
    ) : (
      <p className="mt-1 text-sm text-muted-foreground italic">
        No description.
      </p>
    );
  }

  const save = () => {
    const trimmed = draft.trim();
    update.mutate(
      { description: trimmed.length > 0 ? trimmed : null },
      { onSuccess: () => onStop() }
    );
  };

  return (
    <div className="mt-1 space-y-2">
      <Textarea
        value={draft}
        onChange={(e) => setDraft(e.target.value)}
        rows={3}
        placeholder="Describe this project…"
        autoFocus
      />
      <div className="flex items-center gap-2">
        <Button size="sm" onClick={save} disabled={update.isPending}>
          {update.isPending ? "Saving…" : "Save"}
        </Button>
        <Button
          size="sm"
          variant="outline"
          onClick={onStop}
          disabled={update.isPending}
        >
          Cancel
        </Button>
      </div>
    </div>
  );
}

function ProjectDetailPage() {
  const { projectId } = Route.useParams();
  const navigate = useNavigate();
  const { data: project, isLoading } = useProject(projectId);
  const del = useDeleteProject();
  const [editingDescription, setEditingDescription] = useState(false);

  if (isLoading) return <p className="text-muted-foreground">Loading…</p>;
  if (!project) return <p className="text-muted-foreground">Not found.</p>;

  return (
    <div className="space-y-6">
      <div className="flex items-start justify-between gap-4">
        <div className="flex-1 min-w-0">
          <h2 className="text-2xl font-semibold tracking-tight">{project.name}</h2>
          <ProjectDescriptionEditor
            project={project}
            editing={editingDescription}
            onStop={() => setEditingDescription(false)}
          />
        </div>
        <DropdownMenu>
          <DropdownMenuTrigger
            render={
              <Button variant="outline" size="icon" aria-label="More actions">
                <MoreHorizontal className="h-4 w-4" />
              </Button>
            }
          />
          <DropdownMenuContent align="end">
            <DropdownMenuItem onClick={() => setEditingDescription(true)}>
              Edit description
            </DropdownMenuItem>
            <DropdownMenuItem
              onClick={() => {
                if (confirm("Delete this project? Local notes will be removed.")) {
                  del.mutate(project.id, {
                    onSuccess: () => navigate({ to: "/projects" }),
                  });
                }
              }}
            >
              Delete
            </DropdownMenuItem>
          </DropdownMenuContent>
        </DropdownMenu>
      </div>

      <Tabs defaultValue="general">
        <TabsList>
          <TabsTrigger value="general">General</TabsTrigger>
          <TabsTrigger value="kb">
            Sources ({project.kbItems.length})
          </TabsTrigger>
          <TabsTrigger value="versions">Versions</TabsTrigger>
          {__ONTOLOGIES_FF__ && (
            <TabsTrigger value="ontology">Ontology</TabsTrigger>
          )}
          <TabsTrigger value="facts">Facts</TabsTrigger>
          {__WARNINGS_FF__ && (
            <TabsTrigger value="warnings">Warnings</TabsTrigger>
          )}
          <TabsTrigger value="mcp">MCP</TabsTrigger>
          <TabsTrigger value="history">History</TabsTrigger>
          <TabsTrigger value="search">Search</TabsTrigger>
        </TabsList>
        <TabsContent value="general" className="mt-4">
          <ProjectGeneralPanel project={project} />
        </TabsContent>
        {__ONTOLOGIES_FF__ && (
          <TabsContent value="ontology" className="mt-4">
            <ProjectOntologyPanel project={project} />
          </TabsContent>
        )}
        <TabsContent value="kb" className="mt-4">
          <ProjectKbPanel project={project} />
        </TabsContent>
        <TabsContent value="versions" className="mt-4">
          <ProjectVersionsPanel project={project} />
        </TabsContent>
        <TabsContent value="facts" className="mt-4">
          <ProjectFactsPanel project={project} />
        </TabsContent>
        {__WARNINGS_FF__ && (
          <TabsContent value="warnings" className="mt-4">
            <ProjectWarningsPanel project={project} />
          </TabsContent>
        )}
        <TabsContent value="mcp" className="mt-4 space-y-4">
          <ProjectMcpPanel project={project} />
          <ProjectAdminMcpPanel project={project} />
        </TabsContent>
        <TabsContent value="history" className="mt-4">
          <ProjectHistoryPanel projectId={project.id} />
        </TabsContent>
        <TabsContent value="search" className="mt-4">
          <SearchTester projectId={project.id} />
        </TabsContent>
      </Tabs>
    </div>
  );
}
