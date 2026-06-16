import { useMemo, useState } from "react";
import { Link } from "@tanstack/react-router";
import type { ProjectDetail, Ontology } from "../lib/types";
import {
  useOntologies,
  useOntologyGroup,
  useUpdateProject,
} from "../lib/queries";
import { OntologyGraph } from "./OntologyGraph";
import { OntologyTreeView } from "./OntologyTreeView";
import { OntologyTtlViewer } from "./OntologyTtlViewer";
import { SourceDocumentSheet } from "./SourceDocumentSheet";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";
import { Card, CardContent } from "@/components/ui/card";
import { Tabs, TabsList, TabsTrigger, TabsContent } from "@/components/ui/tabs";
import { Alert, AlertTitle, AlertDescription } from "@/components/ui/alert";

const PIPELINE_LABELS: Record<string, string> = {
  direct: "Direct",
  ner: "NER",
  hybrid: "Hybrid",
};

function pickRun(runs: Ontology[]): Ontology | null {
  if (!runs.length) return null;
  const rank: Record<string, number> = {
    completed: 4,
    generating: 3,
    pending: 2,
    failed: 1,
    cancelled: 0,
  };
  return [...runs].sort(
    (a, b) => (rank[b.status] ?? -1) - (rank[a.status] ?? -1)
  )[0];
}

function OntologyLinker({ projectId }: { projectId: string }) {
  const { data: ontologies } = useOntologies();
  const update = useUpdateProject(projectId);
  const [picking, setPicking] = useState(false);
  const [selected, setSelected] = useState("");

  const groups = useMemo(() => {
    const map = new Map<string, { groupId: string; name: string }>();
    for (const r of ontologies ?? []) {
      if (!map.has(r.groupId))
        map.set(r.groupId, { groupId: r.groupId, name: r.name });
    }
    return Array.from(map.values());
  }, [ontologies]);

  return (
    <div className="space-y-3">
      <div className="rounded-lg border border-dashed p-6 text-sm text-muted-foreground">
        No ontology linked yet.
      </div>
      {picking ? (
        <div className="flex items-center gap-2">
          <select
            value={selected}
            onChange={(e) => setSelected(e.target.value)}
            className="flex h-9 rounded-md border border-input bg-background px-3 text-sm"
          >
            <option value="">Select an ontology…</option>
            {groups.map((g) => (
              <option key={g.groupId} value={g.groupId}>
                {g.name}
              </option>
            ))}
          </select>
          <Button
            disabled={!selected}
            onClick={async () => {
              await update.mutateAsync({ ontologyGroupId: selected });
              setPicking(false);
              setSelected("");
            }}
          >
            Link
          </Button>
          <Button variant="outline" onClick={() => setPicking(false)}>
            Cancel
          </Button>
        </div>
      ) : (
        <Button onClick={() => setPicking(true)}>Link existing ontology</Button>
      )}
    </div>
  );
}

function LinkedOntology({
  project,
  groupId,
}: {
  project: ProjectDetail;
  groupId: string;
}) {
  const { data: runs, isLoading } = useOntologyGroup(groupId);
  const update = useUpdateProject(project.id);
  const [openDoc, setOpenDoc] = useState<{
    id: string;
    highlight?: string;
  } | null>(null);

  if (isLoading) return <p className="text-sm text-muted-foreground">Loading ontology…</p>;

  const run = pickRun(runs ?? []);
  if (!run) {
    return (
      <Alert variant="destructive">
        <AlertTitle>Ontology not found</AlertTitle>
        <AlertDescription>
          The linked ontology no longer exists.{" "}
          <button
            className="underline"
            onClick={() => update.mutate({ ontologyGroupId: null })}
          >
            Unlink
          </button>
        </AlertDescription>
      </Alert>
    );
  }

  const ttl = run.ttlContent;

  return (
    <div className="space-y-4">
      <div className="flex items-start justify-between gap-3">
        <div>
          <div className="font-medium">{run.name}</div>
          <p className="text-xs text-muted-foreground">{run.useCase}</p>
          <div className="mt-2 flex flex-wrap items-center gap-2">
            <Badge variant={run.status === "completed" ? "default" : "secondary"}>
              {run.status}
            </Badge>
            <Badge variant="outline">
              {PIPELINE_LABELS[run.pipeline] ?? run.pipeline}
            </Badge>
          </div>
        </div>
        <div className="flex gap-2 shrink-0">
          <Link
            to="/ontology-group/$groupId"
            params={{ groupId: run.groupId }}
          >
            <Button variant="secondary" size="sm">
              Open full view
            </Button>
          </Link>
          <Button
            variant="outline"
            size="sm"
            onClick={() => update.mutate({ ontologyGroupId: null })}
          >
            Unlink
          </Button>
        </div>
      </div>

      {run.status !== "completed" || !ttl ? (
        <Alert>
          <AlertTitle>Not ready to display</AlertTitle>
          <AlertDescription>
            {run.status === "generating" || run.status === "pending"
              ? "Generation is still in progress."
              : run.status === "failed"
                ? `Generation failed: ${run.errorMessage ?? "unknown error"}`
                : "This ontology has no TTL content yet."}
          </AlertDescription>
        </Alert>
      ) : (
        <Tabs defaultValue="graph">
          <TabsList>
            <TabsTrigger value="graph">Graph</TabsTrigger>
            <TabsTrigger value="tree">Tree</TabsTrigger>
            <TabsTrigger value="ttl">TTL Source</TabsTrigger>
          </TabsList>
          <TabsContent value="graph">
            <Card>
              <CardContent className="p-0">
                <OntologyGraph
                  ttl={ttl}
                  ontologyId={run.id}
                  onSourceClick={(id, highlight) =>
                    setOpenDoc({ id, highlight })
                  }
                />
              </CardContent>
            </Card>
          </TabsContent>
          <TabsContent value="tree">
            <Card>
              <CardContent className="p-0">
                <OntologyTreeView
                  ttl={ttl}
                  ontologyId={run.id}
                  onSourceClick={(id, highlight) =>
                    setOpenDoc({ id, highlight })
                  }
                />
              </CardContent>
            </Card>
          </TabsContent>
          <TabsContent value="ttl">
            <Card>
              <CardContent className="p-0">
                <OntologyTtlViewer ttl={ttl} />
              </CardContent>
            </Card>
          </TabsContent>
        </Tabs>
      )}

      <SourceDocumentSheet
        documentId={openDoc?.id ?? null}
        highlight={openDoc?.highlight}
        onClose={() => setOpenDoc(null)}
      />
    </div>
  );
}

export function ProjectOntologyPanel({ project }: { project: ProjectDetail }) {
  if (!project.ontologyGroupId) {
    return <OntologyLinker projectId={project.id} />;
  }
  return (
    <LinkedOntology project={project} groupId={project.ontologyGroupId} />
  );
}
