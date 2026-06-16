import { Button } from "@/components/ui/button";
import {
  FolderIcon,
  Loader2Icon,
  TrashIcon,
  XCircleIcon,
} from "lucide-react";
import {
  useCancelSourceImportJob,
  useDeleteProjectSource,
  useSourceImportJob,
} from "../lib/queries";
import type { IntegrationSource } from "../lib/types";

interface Props {
  projectId: string;
  sources: IntegrationSource[];
  selectedSourceId: string | null;
  onSelectSource: (sourceId: string) => void;
}

function SourceRow({
  source,
  projectId,
  selected,
  onSelect,
}: {
  source: IntegrationSource;
  projectId: string;
  selected: boolean;
  onSelect: () => void;
}) {
  const job = source.latestJob;
  const isActive = job?.status === "pending" || job?.status === "running";
  // Poll while the job is active — each tick invalidates the project so the
  // source's itemCount and lastSyncAt refresh as assets land.
  useSourceImportJob(isActive ? job?.id ?? null : null, projectId);
  const cancel = useCancelSourceImportJob();
  const del = useDeleteProjectSource(projectId);

  return (
    <div
      onClick={onSelect}
      className={`group flex items-center gap-2 rounded px-2 py-1 text-sm cursor-pointer hover:bg-accent/60 ${
        selected ? "bg-accent" : ""
      }`}
    >
      <FolderIcon className="h-4 w-4 shrink-0 text-muted-foreground" />
      <span className="truncate flex-1">{source.displayName}</span>
      {isActive && (
        <Loader2Icon
          className="h-3.5 w-3.5 shrink-0 animate-spin text-muted-foreground"
          aria-label="Importing"
        />
      )}
      <div
        className="flex items-center gap-0.5 opacity-0 group-hover:opacity-100 transition-opacity"
        onClick={(e) => e.stopPropagation()}
      >
        {isActive && job && (
          <Button
            size="icon-sm"
            variant="ghost"
            title="Cancel import"
            onClick={() => cancel.mutate(job.id)}
          >
            <XCircleIcon className="h-3.5 w-3.5" />
          </Button>
        )}
        <Button
          size="icon-sm"
          variant="ghost"
          title="Remove source"
          disabled={isActive}
          onClick={() => {
            if (isActive) return;
            if (
              !confirm(
                `Remove source "${source.displayName}" and its ${source.itemCount} item${
                  source.itemCount === 1 ? "" : "s"
                }?`
              )
            )
              return;
            del.mutate(source.id);
          }}
        >
          <TrashIcon className="h-3.5 w-3.5" />
        </Button>
      </div>
    </div>
  );
}

export function ProjectSourcesList({
  projectId,
  sources,
  selectedSourceId,
  onSelectSource,
}: Props) {
  if (sources.length === 0) {
    return (
      <div className="p-3 text-xs text-muted-foreground italic">
        No imported sources yet.
      </div>
    );
  }
  return (
    <div className="flex flex-col">
      {sources.map((s) => (
        <SourceRow
          key={s.id}
          source={s}
          projectId={projectId}
          selected={selectedSourceId === s.id}
          onSelect={() => onSelectSource(s.id)}
        />
      ))}
    </div>
  );
}

// Status footer shown at the bottom of the right-pane Assets view while a
// source is selected. Surfaces stage/progress and the counts from the latest
// job.
export function SourceSyncStatus({
  projectId,
  source,
}: {
  projectId: string;
  source: IntegrationSource;
}) {
  const job = source.latestJob;
  const isActive = job?.status === "pending" || job?.status === "running";
  const live = useSourceImportJob(isActive ? job?.id ?? null : null, projectId);
  const effectiveJob = live.data ?? job;
  if (!effectiveJob) return null;

  const { status, progress, progressStage, docsCreated, docsSkipped, errorMessage } =
    effectiveJob;

  const statusLabel =
    status === "running" || status === "pending"
      ? `Importing… ${progress}%`
      : status === "completed"
        ? "Synced"
        : status === "failed"
          ? "Failed"
          : status === "cancelled"
            ? "Cancelled"
            : status;

  return (
    <div className="border-t bg-muted/30 px-4 py-2 text-xs text-muted-foreground">
      <div className="flex items-center gap-2">
        {isActive && <Loader2Icon className="h-3 w-3 animate-spin" />}
        <span className="font-medium text-foreground">{statusLabel}</span>
        {progressStage && <span>· {progressStage}</span>}
        <span className="ml-auto">
          {docsCreated} created · {docsSkipped} skipped
        </span>
      </div>
      {status === "failed" && errorMessage && (
        <div className="mt-1 text-red-600" title={errorMessage}>
          {errorMessage}
        </div>
      )}
    </div>
  );
}
