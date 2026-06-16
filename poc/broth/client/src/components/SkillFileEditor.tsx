import { useEffect, useState } from "react";
import { useSkillFile, useWriteSkillFile } from "../lib/queries";
import { Button } from "@/components/ui/button";
import { Textarea } from "@/components/ui/textarea";

export function SkillFileEditor({
  skillId,
  versionId,
  path,
  canEdit,
}: {
  skillId: string;
  versionId: string;
  path: string;
  canEdit: boolean;
}) {
  const { data, isLoading } = useSkillFile(skillId, versionId, path);
  const write = useWriteSkillFile(skillId, versionId);
  const [draft, setDraft] = useState("");
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    setDraft(data?.content ?? "");
    setError(null);
  }, [data?.id]);

  if (isLoading || !data) {
    return <p className="p-4 text-sm text-muted-foreground">Loading…</p>;
  }

  const isText = data.content !== null;

  if (!isText) {
    const isImage = data.mimeType.startsWith("image/");
    if (isImage && data.binaryContent) {
      return (
        <div className="p-4">
          <img
            src={`data:${data.mimeType};base64,${data.binaryContent}`}
            alt={path}
            className="max-w-full"
          />
          <p className="mt-2 text-xs text-muted-foreground">
            Binary file, {data.sizeBytes} bytes, {data.mimeType}
          </p>
        </div>
      );
    }
    return (
      <p className="p-4 text-sm text-muted-foreground">
        Binary file ({data.mimeType}, {data.sizeBytes} bytes). Replace via the Upload button.
      </p>
    );
  }

  const dirty = draft !== (data.content ?? "");

  return (
    <div className="flex h-full flex-col">
      <div className="flex items-center justify-between border-b px-4 py-2 text-sm">
        <span className="font-mono">{path}</span>
        <div className="flex items-center gap-2">
          {error && <span className="text-destructive text-xs">{error}</span>}
          {canEdit && (
            <Button
              size="sm"
              disabled={!dirty || write.isPending}
              onClick={() =>
                write.mutate(
                  { path, content: draft, mimeType: data.mimeType },
                  {
                    onError: (e) => setError((e as Error).message),
                    onSuccess: () => setError(null),
                  }
                )
              }
            >
              {write.isPending ? "Saving…" : "Save"}
            </Button>
          )}
        </div>
      </div>
      <Textarea
        className="flex-1 resize-none rounded-none border-0 font-mono text-sm"
        value={draft}
        onChange={(e) => setDraft(e.target.value)}
        readOnly={!canEdit}
      />
    </div>
  );
}
