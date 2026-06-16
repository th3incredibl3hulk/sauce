import { createFileRoute, Link, redirect } from "@tanstack/react-router";
import { useState } from "react";
import { useSkills, useProjects } from "../lib/queries";
import type { SkillScope } from "../lib/queries";
import { CreateSkillDialog } from "../components/CreateSkillDialog";
import { MarketplaceButton } from "../components/MarketplaceSettingsCard";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Badge } from "@/components/ui/badge";
import {
  Card,
  CardHeader,
  CardTitle,
  CardDescription,
  CardContent,
} from "@/components/ui/card";

declare const __SKILLS_FF__: boolean;
declare const __ONTOLOGIES_FF__: boolean;

export const Route = createFileRoute("/skills")({
  beforeLoad: () => {
    if (!__SKILLS_FF__)
      throw redirect({ to: __ONTOLOGIES_FF__ ? "/ontologies" : "/projects" });
  },
  component: SkillsPage,
});

function SkillsPage() {
  const [q, setQ] = useState("");
  const [scope, setScope] = useState<SkillScope>("all");
  const [projectId, setProjectId] = useState<string>("");
  const [showCreate, setShowCreate] = useState(false);

  const { data: skills, isLoading } = useSkills({
    q: q.trim() || undefined,
    scope,
    projectId: projectId || undefined,
  });
  const { data: projects } = useProjects();

  const projectName = (id: string | null) =>
    id ? projects?.find((p) => p.id === id)?.name ?? "Unknown project" : null;

  return (
    <div>
      <div className="flex items-center justify-between mb-6">
        <div>
          <h2 className="text-2xl font-semibold tracking-tight">Skills</h2>
          <p className="text-sm text-muted-foreground">
            Author, version, and publish Claude Code skills. Published skills can be served through a
            plugin marketplace.
          </p>
        </div>
        <div className="flex items-center gap-2">
          <MarketplaceButton />
          <Button onClick={() => setShowCreate(true)} size="lg">
            + New Skill
          </Button>
        </div>
      </div>

      <div className="mb-4 flex flex-wrap items-center gap-3">
        <Input
          placeholder="Search name, description, frontmatter…"
          value={q}
          onChange={(e) => setQ(e.target.value)}
          className="max-w-xs"
        />
        <select
          className="flex h-9 rounded-md border border-input bg-background px-3 py-1 text-sm shadow-sm"
          value={scope}
          onChange={(e) => setScope(e.target.value as SkillScope)}
        >
          <option value="all">All skills</option>
          <option value="generic">Generic only</option>
          <option value="project">Project-bound only</option>
        </select>
        <select
          className="flex h-9 rounded-md border border-input bg-background px-3 py-1 text-sm shadow-sm"
          value={projectId}
          onChange={(e) => setProjectId(e.target.value)}
        >
          <option value="">All projects</option>
          {projects?.map((p) => (
            <option key={p.id} value={p.id}>
              {p.name}
            </option>
          ))}
        </select>
      </div>

      <CreateSkillDialog open={showCreate} onOpenChange={setShowCreate} />

      {isLoading ? (
        <p className="text-muted-foreground">Loading…</p>
      ) : !skills || skills.length === 0 ? (
        <div className="flex flex-col items-center justify-center rounded-lg border border-dashed p-12 text-center">
          <p className="text-muted-foreground">No skills match. Click "+ New Skill" to start.</p>
        </div>
      ) : (
        <div className="grid gap-4 grid-cols-1 md:grid-cols-2 lg:grid-cols-3">
          {skills.map((s) => (
            <Link
              key={s.id}
              to="/skills/$skillId"
              params={{ skillId: s.id }}
              className="block rounded-xl focus:outline-none focus-visible:ring-2 focus-visible:ring-ring"
            >
              <Card className="h-full transition-colors hover:bg-accent/40 cursor-pointer">
                <CardHeader>
                  <div className="flex items-start justify-between gap-2">
                    <CardTitle className="truncate">{s.displayName}</CardTitle>
                    <div className="flex shrink-0 gap-1">
                      {s.latestPublishedVersionId ? (
                        <Badge variant="default">Published</Badge>
                      ) : (
                        <Badge variant="secondary">Draft</Badge>
                      )}
                    </div>
                  </div>
                  <CardDescription className="line-clamp-3">{s.description}</CardDescription>
                </CardHeader>
                <CardContent className="text-xs text-muted-foreground">
                  <div className="flex items-center justify-between">
                    <code className="truncate">{s.name}</code>
                    {s.projectId ? (
                      <Badge variant="outline">{projectName(s.projectId)}</Badge>
                    ) : (
                      <Badge variant="outline">Generic</Badge>
                    )}
                  </div>
                </CardContent>
              </Card>
            </Link>
          ))}
        </div>
      )}
    </div>
  );
}
