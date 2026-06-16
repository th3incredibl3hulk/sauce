import { createFileRoute, Link } from "@tanstack/react-router";
import { useState } from "react";
import { useProjects } from "../lib/queries";
import { CreateProjectDialog } from "../components/CreateProjectDialog";
import { Button } from "@/components/ui/button";
import {
  Card,
  CardHeader,
  CardTitle,
  CardDescription,
} from "@/components/ui/card";

export const Route = createFileRoute("/projects")({
  component: ProjectsPage,
});

function ProjectsPage() {
  const { data: projects, isLoading } = useProjects();
  const [showCreate, setShowCreate] = useState(false);

  return (
    <div>
      <div className="flex items-center justify-between mb-6">
        <div>
          <h2 className="text-2xl font-semibold tracking-tight">Projects</h2>
          <p className="text-sm text-muted-foreground">
            Gather the context needed (knowledge base, facts, ...) and expose it to your agents
          </p>
        </div>
        <Button onClick={() => setShowCreate(true)} size="lg">
          + New Project
        </Button>
      </div>

      <CreateProjectDialog open={showCreate} onOpenChange={setShowCreate} />

      {isLoading ? (
        <p className="text-muted-foreground">Loading...</p>
      ) : !projects || projects.length === 0 ? (
        <div className="flex flex-col items-center justify-center rounded-lg border border-dashed p-12 text-center">
          <p className="text-muted-foreground">
            No projects yet. Click "+ New Project" to create one.
          </p>
        </div>
      ) : (
        <div className="grid gap-4 grid-cols-1 md:grid-cols-2 lg:grid-cols-3">
          {projects.map((p) => (
            <Link
              key={p.id}
              to="/projects/$projectId"
              params={{ projectId: p.id }}
              className="block rounded-xl focus:outline-none focus-visible:ring-2 focus-visible:ring-ring"
            >
              <Card className="transition-colors hover:bg-accent/40 cursor-pointer">
                <CardHeader>
                  <CardTitle>{p.name}</CardTitle>
                  <CardDescription className="line-clamp-2">
                    {p.description || "No description"}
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
