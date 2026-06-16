import { useRef, useState } from "react";
import type { DragEvent } from "react";
import { useCreateOntology } from "../lib/queries";
import type { CreateOntologyProgress } from "../lib/queries";
import { useNavigate } from "@tanstack/react-router";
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
import { Tabs, TabsList, TabsTrigger, TabsContent } from "@/components/ui/tabs";
import { CollibraSourcePicker } from "./CollibraSourcePicker";
import type { CollibraSelection } from "../lib/types";

declare const __PIPELINE_FF__: boolean;

const PIPELINES = [
  { id: "direct", label: "Direct", desc: "Send full documents to Claude" },
  {
    id: "ner",
    label: "NER",
    desc: "Extract triples locally first, then send to Claude",
  },
  {
    id: "hybrid",
    label: "Hybrid",
    desc: "Classify each document and route ontologies/glossaries/synonyms to cheap extractors before calling Claude",
  },
] as const;

const ACCEPTED_EXTS = [".md", ".txt", ".csv"];

function hasAcceptedExt(name: string) {
  const lower = name.toLowerCase();
  return ACCEPTED_EXTS.some((ext) => lower.endsWith(ext));
}

function fileKey(f: File) {
  return `${f.name}::${f.size}::${f.lastModified}`;
}

function extensionLabel(name: string) {
  const dot = name.lastIndexOf(".");
  const ext = dot >= 0 ? name.slice(dot + 1) : name;
  return ext.toUpperCase().slice(0, 4) || "?";
}

async function readAllEntries(
  reader: FileSystemDirectoryReader
): Promise<FileSystemEntry[]> {
  const all: FileSystemEntry[] = [];
  while (true) {
    const batch = await new Promise<FileSystemEntry[]>((resolve, reject) => {
      reader.readEntries(resolve, reject);
    });
    if (batch.length === 0) break;
    all.push(...batch);
  }
  return all;
}

async function filesFromEntry(entry: FileSystemEntry): Promise<File[]> {
  if (entry.name.startsWith(".")) return [];
  if (entry.isFile) {
    const fileEntry = entry as FileSystemFileEntry;
    if (!hasAcceptedExt(fileEntry.name)) return [];
    const file = await new Promise<File>((resolve, reject) => {
      fileEntry.file(resolve, reject);
    });
    return [file];
  }
  if (entry.isDirectory) {
    const dirEntry = entry as FileSystemDirectoryEntry;
    const children = await readAllEntries(dirEntry.createReader());
    const nested = await Promise.all(children.map(filesFromEntry));
    return nested.flat();
  }
  return [];
}

async function collectFiles(dt: DataTransfer): Promise<File[]> {
  const items = dt.items ? Array.from(dt.items) : [];
  if (items.length > 0 && typeof items[0].webkitGetAsEntry === "function") {
    const entries = items
      .map((item) => item.webkitGetAsEntry())
      .filter((e): e is FileSystemEntry => !!e);
    const nested = await Promise.all(entries.map(filesFromEntry));
    return nested.flat();
  }
  return Array.from(dt.files).filter((f) => hasAcceptedExt(f.name));
}

export function CreateOntologyDialog({
  open,
  onOpenChange,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const create = useCreateOntology();
  const navigate = useNavigate();
  const fileRef = useRef<HTMLInputElement>(null);
  const [name, setName] = useState("");
  const [useCase, setUseCase] = useState("");
  const [files, setFiles] = useState<File[]>([]);
  const [pipeline, setPipeline] = useState<string>("ner");
  const [progress, setProgress] = useState<CreateOntologyProgress | null>(null);
  const [dragActive, setDragActive] = useState(false);
  const [collibraSelections, setCollibraSelections] = useState<CollibraSelection[]>([]);
  const [sourceTab, setSourceTab] = useState<"files" | "collibra">("files");

  function addFiles(incoming: File[]) {
    if (incoming.length === 0) return;
    setFiles((prev) => {
      const seen = new Set(prev.map(fileKey));
      const merged = [...prev];
      for (const f of incoming) {
        const key = fileKey(f);
        if (seen.has(key)) continue;
        seen.add(key);
        merged.push(f);
      }
      return merged;
    });
  }

  function handleFilesChange() {
    const selected = fileRef.current?.files;
    if (!selected) return;
    addFiles(Array.from(selected).filter((f) => hasAcceptedExt(f.name)));
    if (fileRef.current) fileRef.current.value = "";
  }

  function resetFiles() {
    setFiles([]);
    setProgress(null);
  }

  function handleDragOver(e: DragEvent<HTMLDivElement>) {
    e.preventDefault();
    if (!dragActive) setDragActive(true);
  }

  function handleDragLeave(e: DragEvent<HTMLDivElement>) {
    e.preventDefault();
    setDragActive(false);
  }

  async function handleDrop(e: DragEvent<HTMLDivElement>) {
    e.preventDefault();
    setDragActive(false);
    if (busy) return;
    const collected = await collectFiles(e.dataTransfer);
    addFiles(collected);
  }

  function handleSubmit(e: React.FormEvent) {
    e.preventDefault();
    setProgress(null);
    create.mutate(
      {
        name,
        useCase,
        files,
        pipelines: [pipeline],
        collibraSelections,
        onProgress: setProgress,
      },
      {
        onSuccess: (runs) => {
          setProgress(null);
          onOpenChange(false);
          if (runs.length > 0) {
            navigate({
              to: "/ontology-group/$groupId",
              params: { groupId: runs[0].groupId },
            });
          }
        },
      }
    );
  }

  const collibraGlossaryCount = collibraSelections.length;
  const canSubmit =
    !!pipeline && (files.length > 0 || collibraGlossaryCount > 0);

  const busy = create.isPending;
  return (
    <Dialog
      open={open}
      onOpenChange={(next) => {
        if (busy && !next) return;
        onOpenChange(next);
      }}
    >
      <DialogContent className="sm:max-w-4xl">
        <form onSubmit={handleSubmit} className="min-w-0">
          <DialogHeader>
            <DialogTitle>Create Ontology</DialogTitle>
            <DialogDescription>
              Define a new ontology by providing a name, use case, and source
              documents.
            </DialogDescription>
          </DialogHeader>

          <div className="grid min-w-0 gap-4 py-4">
            <div className="grid gap-2">
              <Label htmlFor="name">Name</Label>
              <Input
                id="name"
                required
                value={name}
                onChange={(e) => setName(e.target.value)}
                placeholder="e.g. Release Management Ontology"
              />
            </div>

            <div className="grid gap-2">
              <Label htmlFor="useCase">Use Case</Label>
              <Textarea
                id="useCase"
                required
                value={useCase}
                onChange={(e) => setUseCase(e.target.value)}
                rows={3}
                placeholder="Describe what this ontology should model..."
              />
            </div>

            <div className={`grid gap-2 ${__PIPELINE_FF__ ? "" : "hidden"}`}>
              <Label>Pipeline</Label>
              <div className="space-y-2">
                {PIPELINES.map((p) => (
                  <label
                    key={p.id}
                    className={`flex items-start gap-3 rounded-lg border p-3 transition-colors cursor-pointer ${
                      pipeline === p.id
                        ? "border-primary bg-primary/5"
                        : "hover:bg-muted/50"
                    }`}
                  >
                    <input
                      type="radio"
                      name="pipeline"
                      value={p.id}
                      checked={pipeline === p.id}
                      onChange={() => setPipeline(p.id)}
                      className="mt-1 accent-primary"
                    />
                    <div>
                      <span className="text-sm font-medium">{p.label}</span>
                      <p className="text-xs text-muted-foreground">{p.desc}</p>
                    </div>
                  </label>
                ))}
              </div>
            </div>

            <div className="grid min-w-0 gap-2">
              <Label>Source</Label>
              <Tabs
                className="min-w-0"
                value={sourceTab}
                onValueChange={(v) => setSourceTab(v as "files" | "collibra")}
              >
                <TabsList>
                  <TabsTrigger value="files">
                    Files{files.length > 0 ? ` (${files.length})` : ""}
                  </TabsTrigger>
                  <TabsTrigger value="collibra">
                    Collibra
                    {collibraGlossaryCount > 0 ? ` (${collibraGlossaryCount})` : ""}
                  </TabsTrigger>
                </TabsList>
                <TabsContent value="files" className="mt-3">
                  <div
                    className={`flex flex-col items-center justify-center rounded-lg border-2 border-dashed p-6 transition-colors ${
                      dragActive
                        ? "border-primary bg-primary/5"
                        : "hover:border-primary/40 hover:bg-muted/50"
                    }`}
                    onDragOver={handleDragOver}
                    onDragLeave={handleDragLeave}
                    onDrop={handleDrop}
                  >
                    <input
                      ref={fileRef}
                      type="file"
                      multiple
                      accept=".md,.txt,.csv"
                      className="hidden"
                      onChange={handleFilesChange}
                    />
                    <Button
                      type="button"
                      variant="secondary"
                      size="sm"
                      onClick={() => fileRef.current?.click()}
                      disabled={busy}
                    >
                      Browse…
                    </Button>
                    <p className="text-sm text-muted-foreground mt-2">
                      or drag files or a folder here
                    </p>
                    <p className="text-xs text-muted-foreground/60 mt-1">
                      .md, .txt, .csv
                    </p>
                  </div>
                </TabsContent>
                <TabsContent value="collibra" className="mt-3 min-w-0">
                  <CollibraSourcePicker
                    selections={collibraSelections}
                    onSelectionChange={setCollibraSelections}
                  />
                </TabsContent>
              </Tabs>

              {files.length > 0 && (
                <div className="mt-1 space-y-2">
                  <div className="flex items-center justify-between">
                    <span className="text-sm text-muted-foreground">
                      {files.length} file{files.length === 1 ? "" : "s"} selected
                    </span>
                    <Button
                      type="button"
                      variant="ghost"
                      size="xs"
                      onClick={resetFiles}
                      disabled={busy}
                    >
                      Reset
                    </Button>
                  </div>

                  <div className="grid grid-cols-8 gap-1.5 max-h-56 overflow-auto rounded-lg border p-2 sm:grid-cols-10">
                    {files.map((file, i) => {
                      const fileProgress = progress?.files[i];
                      const status = fileProgress?.status ?? "pending";
                      const percent = fileProgress?.percent ?? 0;
                      const tone =
                        status === "done"
                          ? "bg-emerald-500/15 ring-emerald-500 text-emerald-800"
                          : status === "failed"
                            ? "bg-red-500/15 ring-red-500 text-red-800"
                            : status === "uploading"
                              ? "bg-muted ring-primary text-foreground"
                              : "bg-muted ring-border text-muted-foreground";
                      const tooltip = fileProgress?.error
                        ? `${file.name}\n${fileProgress.error}`
                        : file.name;
                      return (
                        <div
                          key={`${fileKey(file)}-${i}`}
                          title={tooltip}
                          className={`relative flex h-10 w-10 items-center justify-center rounded ring-1 ${tone}`}
                        >
                          <span className="text-[10px] font-semibold tracking-wide">
                            {extensionLabel(file.name)}
                          </span>
                          {status === "uploading" && (
                            <div className="absolute bottom-0 left-0 h-0.5 bg-primary transition-[width]"
                              style={{ width: `${percent}%` }}
                            />
                          )}
                        </div>
                      );
                    })}
                  </div>

                  {progress && (
                    <div className="space-y-1">
                      <div className="text-xs text-muted-foreground">
                        {progress.files.filter((f) => f.status === "done").length}
                        /{progress.files.length} uploaded
                      </div>
                      <div className="h-1 w-full rounded bg-muted overflow-hidden">
                        <div
                          className="h-full bg-primary transition-[width]"
                          style={{
                            width: `${
                              progress.files.length === 0
                                ? 0
                                : (progress.files.filter((f) => f.status === "done")
                                    .length /
                                    progress.files.length) *
                                  100
                            }%`,
                          }}
                        />
                      </div>
                    </div>
                  )}
                </div>
              )}

              {progress?.phase === "creating" && (
                <div className="text-xs text-muted-foreground italic">
                  Creating ontology…
                </div>
              )}
            </div>
          </div>

          <DialogFooter>
            <Button
              type="button"
              variant="outline"
              onClick={() => onOpenChange(false)}
              disabled={busy}
            >
              Cancel
            </Button>
            <Button type="submit" disabled={busy || !canSubmit}>
              {busy
                ? progress?.phase === "creating"
                  ? "Creating…"
                  : "Uploading…"
                : "Create"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
