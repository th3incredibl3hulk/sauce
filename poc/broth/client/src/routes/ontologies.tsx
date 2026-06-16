import { createFileRoute, Link, redirect } from "@tanstack/react-router";
import { useOntologies } from "../lib/queries";
import { CreateOntologyDialog } from "../components/CreateOntologyDialog";
import { useMemo, useState } from "react";
import type { Ontology } from "../lib/types";
import { Button } from "@/components/ui/button";
import {
  Card,
  CardHeader,
  CardTitle,
  CardDescription,
} from "@/components/ui/card";

declare const __ONTOLOGIES_FF__: boolean;

export const Route = createFileRoute("/ontologies")({
  beforeLoad: () => {
    if (!__ONTOLOGIES_FF__) throw redirect({ to: "/projects" });
  },
  component: OntologiesPage,
});

// Legacy data may contain multiple runs per groupId. Pick the most advanced one.
function pickBestByGroup(ontologies: Ontology[]): Ontology[] {
  const rank: Record<string, number> = {
    completed: 4,
    generating: 3,
    pending: 2,
    failed: 1,
    cancelled: 0,
  };
  const byGroup = new Map<string, Ontology>();
  for (const o of ontologies) {
    const cur = byGroup.get(o.groupId);
    if (!cur || (rank[o.status] ?? -1) > (rank[cur.status] ?? -1)) {
      byGroup.set(o.groupId, o);
    }
  }
  return Array.from(byGroup.values()).sort((a, b) =>
    b.createdAt.localeCompare(a.createdAt)
  );
}

function OntologiesPage() {
  const { data: ontologies, isLoading } = useOntologies();
  const [showCreate, setShowCreate] = useState(false);

  const rows = useMemo(
    () => (ontologies ? pickBestByGroup(ontologies) : []),
    [ontologies]
  );

  return (
    <div>
      <div className="flex items-center justify-between mb-6">
        <div>
          <h2 className="text-2xl font-semibold tracking-tight">Ontologies</h2>
          <p className="text-sm text-muted-foreground">
            Manage and explore your generated ontologies.
          </p>
        </div>
        <Button onClick={() => setShowCreate(true)} size="lg">
          + New Ontology
        </Button>
      </div>

      <CreateOntologyDialog open={showCreate} onOpenChange={setShowCreate} />

      {isLoading ? (
        <p className="text-muted-foreground">Loading...</p>
      ) : !rows.length ? (
        <div className="flex flex-col items-center justify-center rounded-lg border border-dashed p-12 text-center">
          <p className="text-muted-foreground">
            No ontologies yet. Click "+ New Ontology" to create one.
          </p>
        </div>
      ) : (
        <div className="grid gap-4 grid-cols-1 md:grid-cols-2 lg:grid-cols-3">
          {rows.map((o) => (
            <Link
              key={o.groupId}
              to="/ontology-group/$groupId"
              params={{ groupId: o.groupId }}
              className="block rounded-xl focus:outline-none focus-visible:ring-2 focus-visible:ring-ring"
            >
              <Card className="transition-colors hover:bg-accent/40 cursor-pointer">
                <CardHeader>
                  <CardTitle>{o.name}</CardTitle>
                  <CardDescription className="line-clamp-2">
                    {o.useCase}
                  </CardDescription>
                </CardHeader>
              </Card>
            </Link>
          ))}
        </div>
      )}
    </div>
  );
}
