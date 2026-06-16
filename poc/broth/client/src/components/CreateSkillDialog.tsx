import { useState } from "react";
import { useNavigate } from "@tanstack/react-router";
import { useCreateSkill, useProjects } from "../lib/queries";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogDescription,
  DialogFooter,
} from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { Label } from "@/components/ui/label";

export function CreateSkillDialog({
  open,
  onOpenChange,
  defaultProjectId,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  defaultProjectId?: string | null;
}) {
  const create = useCreateSkill();
  const { data: projects } = useProjects();
  const navigate = useNavigate();
  const [displayName, setDisplayName] = useState("");
  const [name, setName] = useState("");
  const [description, setDescription] = useState("");
  const [projectId, setProjectId] = useState<string>(defaultProjectId ?? "");

  function handleSubmit(e: React.FormEvent) {
    e.preventDefault();
    create.mutate(
      {
        displayName,
        name: name || undefined,
        description,
        projectId: projectId || null,
      },
      {
        onSuccess: (skill) => {
          onOpenChange(false);
          setDisplayName("");
          setName("");
          setDescription("");
          navigate({ to: "/skills/$skillId", params: { skillId: skill.id } });
        },
      }
    );
  }

  const busy = create.isPending;

  return (
    <Dialog open={open} onOpenChange={(n) => !busy && onOpenChange(n)}>
      <DialogContent className="sm:max-w-lg">
        <form onSubmit={handleSubmit}>
          <DialogHeader>
            <DialogTitle>Create Skill</DialogTitle>
            <DialogDescription>
              A skill packages a SKILL.md plus optional scripts, references, and assets. You can
              bind it to a project or leave it generic.
            </DialogDescription>
          </DialogHeader>

          <div className="grid gap-4 py-4">
            <div className="grid gap-2">
              <Label htmlFor="displayName">Display name</Label>
              <Input
                id="displayName"
                required
                value={displayName}
                onChange={(e) => setDisplayName(e.target.value)}
                placeholder="e.g. Release Notes Writer"
              />
            </div>
            <div className="grid gap-2">
              <Label htmlFor="name">Slug (optional)</Label>
              <Input
                id="name"
                value={name}
                onChange={(e) => setName(e.target.value)}
                placeholder="auto-derived from display name"
              />
            </div>
            <div className="grid gap-2">
              <Label htmlFor="description">Description</Label>
              <Textarea
                id="description"
                required
                rows={3}
                value={description}
                onChange={(e) => setDescription(e.target.value)}
                placeholder="When Claude should use this skill."
              />
            </div>
            <div className="grid gap-2">
              <Label htmlFor="projectId">Bind to project (optional)</Label>
              <select
                id="projectId"
                className="flex h-9 rounded-md border border-input bg-background px-3 py-1 text-sm shadow-sm"
                value={projectId}
                onChange={(e) => setProjectId(e.target.value)}
              >
                <option value="">Generic (not bound)</option>
                {projects?.map((p) => (
                  <option key={p.id} value={p.id}>
                    {p.name}
                  </option>
                ))}
              </select>
            </div>
          </div>

          <DialogFooter>
            <Button type="button" variant="outline" onClick={() => onOpenChange(false)} disabled={busy}>
              Cancel
            </Button>
            <Button type="submit" disabled={busy || !displayName.trim() || !description.trim()}>
              {busy ? "Creating…" : "Create"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
