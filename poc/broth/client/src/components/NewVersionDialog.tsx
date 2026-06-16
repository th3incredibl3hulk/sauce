import { useState } from "react";
import { useCreateSkillVersion } from "../lib/queries";
import type { SkillDetail } from "../lib/types";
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
import { Label } from "@/components/ui/label";

export function NewVersionDialog({
  skill,
  open,
  onOpenChange,
  onCreated,
}: {
  skill: SkillDetail;
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onCreated?: (versionId: string) => void;
}) {
  const create = useCreateSkillVersion(skill.id);
  const [version, setVersion] = useState("");
  const [sourceVersionId, setSourceVersionId] = useState(
    skill.currentVersionId ?? skill.latestPublishedVersionId ?? skill.versions[0]?.id ?? ""
  );

  function handleSubmit(e: React.FormEvent) {
    e.preventDefault();
    create.mutate(
      { version, sourceVersionId: sourceVersionId || undefined },
      {
        onSuccess: (v: unknown) => {
          const id = (v as { id: string }).id;
          setVersion("");
          onOpenChange(false);
          onCreated?.(id);
        },
      }
    );
  }

  const busy = create.isPending;
  return (
    <Dialog open={open} onOpenChange={(n) => !busy && onOpenChange(n)}>
      <DialogContent className="sm:max-w-md">
        <form onSubmit={handleSubmit}>
          <DialogHeader>
            <DialogTitle>New version</DialogTitle>
            <DialogDescription>
              Copies files from the selected source version. The new version starts as Draft.
            </DialogDescription>
          </DialogHeader>
          <div className="grid gap-4 py-4">
            <div className="grid gap-2">
              <Label htmlFor="version">Version</Label>
              <Input
                id="version"
                required
                placeholder="e.g. 1.0.0"
                value={version}
                onChange={(e) => setVersion(e.target.value)}
              />
            </div>
            <div className="grid gap-2">
              <Label htmlFor="source">Copy from</Label>
              <select
                id="source"
                className="flex h-9 rounded-md border border-input bg-background px-3 py-1 text-sm"
                value={sourceVersionId}
                onChange={(e) => setSourceVersionId(e.target.value)}
              >
                <option value="">(empty)</option>
                {skill.versions.map((v) => (
                  <option key={v.id} value={v.id}>
                    {v.version} — {v.status}
                  </option>
                ))}
              </select>
            </div>
          </div>
          <DialogFooter>
            <Button type="button" variant="outline" onClick={() => onOpenChange(false)} disabled={busy}>
              Cancel
            </Button>
            <Button type="submit" disabled={busy || !version.trim()}>
              {busy ? "Creating…" : "Create"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
