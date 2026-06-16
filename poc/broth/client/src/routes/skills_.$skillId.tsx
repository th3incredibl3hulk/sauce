import { createFileRoute, redirect, useNavigate } from "@tanstack/react-router";
import { useEffect, useRef, useState } from "react";
import {
  useSkill,
  useSkillVersion,
  useDeleteSkill,
  useDeleteSkillFile,
  useWriteSkillFile,
  useUploadSkillFiles,
  useUpdateSkillVersion,
} from "../lib/queries";
import { SkillFileTree } from "../components/SkillFileTree";
import { SkillFileEditor } from "../components/SkillFileEditor";
import { NewVersionDialog } from "../components/NewVersionDialog";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";

declare const __SKILLS_FF__: boolean;
declare const __ONTOLOGIES_FF__: boolean;

export const Route = createFileRoute("/skills_/$skillId")({
  beforeLoad: () => {
    if (!__SKILLS_FF__)
      throw redirect({ to: __ONTOLOGIES_FF__ ? "/ontologies" : "/projects" });
  },
  component: SkillViewerPage,
});

function SkillViewerPage() {
  const { skillId } = Route.useParams();
  const navigate = useNavigate();
  const { data: skill, isLoading } = useSkill(skillId);
  const [versionId, setVersionId] = useState<string | null>(null);
  const [selectedPath, setSelectedPath] = useState<string | null>(null);
  const [showNewVersion, setShowNewVersion] = useState(false);

  // Default to current draft when data loads
  useEffect(() => {
    if (skill && !versionId) {
      setVersionId(skill.currentVersionId ?? skill.versions[0]?.id ?? null);
    }
  }, [skill]);

  const { data: version } = useSkillVersion(skillId, versionId);
  const updateVersion = useUpdateSkillVersion(skillId);
  const deleteSkill = useDeleteSkill();
  const deleteFile = useDeleteSkillFile(skillId, versionId ?? "");
  const writeFile = useWriteSkillFile(skillId, versionId ?? "");
  const uploadFiles = useUploadSkillFiles(skillId, versionId ?? "");
  const fileInputRef = useRef<HTMLInputElement>(null);
  const folderInputRef = useRef<HTMLInputElement>(null);

  useEffect(() => {
    if (!version) return;
    if (version.files.length === 0) {
      setSelectedPath(null);
      return;
    }
    if (!selectedPath || !version.files.some((f) => f.path === selectedPath)) {
      const skillMd = version.files.find((f) => f.path === "SKILL.md");
      setSelectedPath(skillMd?.path ?? version.files[0].path);
    }
  }, [version?.id, version?.files.length]);

  if (isLoading || !skill) {
    return <p className="text-muted-foreground">Loading…</p>;
  }

  const canEdit = version?.status !== "published";

  async function handleFilePicker(e: React.ChangeEvent<HTMLInputElement>, asFolder: boolean) {
    const fl = e.target.files;
    if (!fl || fl.length === 0 || !versionId) return;
    const files: File[] = [];
    const paths: string[] = [];
    for (const f of Array.from(fl)) {
      files.push(f);
      const rel = asFolder
        ? (f as File & { webkitRelativePath?: string }).webkitRelativePath || f.name
        : f.name;
      paths.push(rel);
    }
    await uploadFiles.mutateAsync({ files, paths });
    e.target.value = "";
  }

  async function handleAddFile() {
    if (!versionId) return;
    const name = prompt("File path (e.g. references/notes.md)");
    if (!name) return;
    await writeFile.mutateAsync({
      path: name,
      content: "",
      mimeType: name.endsWith(".md") ? "text/markdown" : "text/plain",
    });
    setSelectedPath(name);
  }

  async function handlePublishToggle() {
    if (!version) return;
    const next = version.status === "published" ? "draft" : "published";
    await updateVersion.mutateAsync({ versionId: version.id, status: next });
  }

  return (
    <div className="flex h-full flex-col">
      <div className="mb-4 flex items-start justify-between gap-4">
        <div>
          <div className="flex items-center gap-2">
            <h2 className="text-2xl font-semibold tracking-tight">{skill.displayName}</h2>
            {skill.projectId ? (
              <Badge variant="outline">Project-bound</Badge>
            ) : (
              <Badge variant="outline">Generic</Badge>
            )}
            {skill.latestPublishedVersionId && <Badge>Published</Badge>}
          </div>
          <p className="text-sm text-muted-foreground">
            <code>{skill.name}</code> · {skill.description}
          </p>
        </div>
        <div className="flex items-center gap-2">
          <select
            className="flex h-9 rounded-md border border-input bg-background px-3 py-1 text-sm"
            value={versionId ?? ""}
            onChange={(e) => setVersionId(e.target.value)}
          >
            {skill.versions.map((v) => (
              <option key={v.id} value={v.id}>
                v{v.version} — {v.status}
              </option>
            ))}
          </select>
          <Button variant="outline" onClick={() => setShowNewVersion(true)}>
            New version
          </Button>
          {version && (
            <Button
              variant={version.status === "published" ? "secondary" : "default"}
              disabled={updateVersion.isPending}
              onClick={handlePublishToggle}
            >
              {version.status === "published" ? "Unpublish" : "Publish"}
            </Button>
          )}
          <Button
            variant="outline"
            onClick={() => {
              if (confirm(`Delete skill "${skill.displayName}" and all versions?`)) {
                deleteSkill.mutate(skill.id, {
                  onSuccess: () => navigate({ to: "/skills" }),
                });
              }
            }}
          >
            Delete
          </Button>
        </div>
      </div>

      <NewVersionDialog
        skill={skill}
        open={showNewVersion}
        onOpenChange={setShowNewVersion}
        onCreated={(vid) => setVersionId(vid)}
      />

      <div className="grid flex-1 grid-cols-[280px_1fr] gap-4 overflow-hidden rounded-lg border">
        <div className="flex flex-col border-r bg-card">
          <div className="flex flex-wrap items-center gap-1 border-b p-2">
            <Button size="sm" variant="outline" disabled={!canEdit} onClick={handleAddFile}>
              + File
            </Button>
            <Button
              size="sm"
              variant="outline"
              disabled={!canEdit}
              onClick={() => fileInputRef.current?.click()}
            >
              Upload files
            </Button>
            <Button
              size="sm"
              variant="outline"
              disabled={!canEdit}
              onClick={() => folderInputRef.current?.click()}
            >
              Upload folder
            </Button>
            <input
              ref={fileInputRef}
              type="file"
              multiple
              className="hidden"
              onChange={(e) => handleFilePicker(e, false)}
            />
            <input
              ref={folderInputRef}
              type="file"
              multiple
              // @ts-expect-error non-standard attributes for folder selection
              webkitdirectory=""
              directory=""
              className="hidden"
              onChange={(e) => handleFilePicker(e, true)}
            />
          </div>
          <div className="flex-1 overflow-auto p-2">
            {version ? (
              <SkillFileTree
                files={version.files}
                selectedPath={selectedPath}
                onSelect={setSelectedPath}
                onDelete={canEdit ? (p) => deleteFile.mutate(p) : undefined}
                canEdit={canEdit}
              />
            ) : (
              <p className="p-2 text-sm text-muted-foreground">Loading version…</p>
            )}
          </div>
        </div>
        <div className="flex flex-col overflow-hidden">
          {versionId && selectedPath ? (
            <SkillFileEditor
              skillId={skillId}
              versionId={versionId}
              path={selectedPath}
              canEdit={canEdit}
            />
          ) : (
            <p className="p-4 text-sm text-muted-foreground">
              Select a file from the tree or add a new one.
            </p>
          )}
        </div>
      </div>
    </div>
  );
}
