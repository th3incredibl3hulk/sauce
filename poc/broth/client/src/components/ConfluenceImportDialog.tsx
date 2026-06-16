import { useEffect, useMemo, useState } from "react";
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
import { Checkbox } from "@/components/ui/checkbox";
import {
  useConfluenceSearch,
  useImportProjectConfluencePages,
} from "../lib/queries";
import type {
  ConfluenceSearchResult,
  ConfluenceSelection,
} from "../lib/types";

interface Props {
  projectId: string;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

interface Selected {
  pageId: string;
  title: string;
  spaceName?: string;
  includeChildren: boolean;
}

function extractReason(err: unknown): { message: string; notConfigured: boolean } {
  const reason = (err as { reason?: string } | undefined)?.reason;
  const message = err instanceof Error ? err.message : String(err);
  return { message, notConfigured: reason === "not_configured" };
}

function useDebounced<T>(value: T, delayMs: number): T {
  const [debounced, setDebounced] = useState(value);
  useEffect(() => {
    const t = setTimeout(() => setDebounced(value), delayMs);
    return () => clearTimeout(t);
  }, [value, delayMs]);
  return debounced;
}

export function ConfluenceImportDialog({ projectId, open, onOpenChange }: Props) {
  const [query, setQuery] = useState("");
  const debouncedQuery = useDebounced(query, 300);
  const search = useConfluenceSearch(debouncedQuery);
  const importMut = useImportProjectConfluencePages(projectId);
  const [selected, setSelected] = useState<Selected[]>([]);

  useEffect(() => {
    if (!open) {
      setQuery("");
      setSelected([]);
      importMut.reset();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open]);

  const selectedIds = useMemo(
    () => new Set(selected.map((s) => s.pageId)),
    [selected]
  );

  function addResult(r: ConfluenceSearchResult) {
    if (selectedIds.has(r.id)) return;
    setSelected((prev) => [
      ...prev,
      {
        pageId: r.id,
        title: r.title,
        spaceName: r.spaceName,
        includeChildren: true,
      },
    ]);
  }

  function toggleChildren(pageId: string) {
    setSelected((prev) =>
      prev.map((s) =>
        s.pageId === pageId ? { ...s, includeChildren: !s.includeChildren } : s
      )
    );
  }

  function removeSelected(pageId: string) {
    setSelected((prev) => prev.filter((s) => s.pageId !== pageId));
  }

  async function handleImport() {
    const payload: ConfluenceSelection[] = selected.map((s) => ({
      pageId: s.pageId,
      pageTitle: s.title,
      includeChildren: s.includeChildren,
    }));
    await importMut.mutateAsync(payload);
    onOpenChange(false);
  }

  const searchError = search.isError ? extractReason(search.error) : null;
  const importError = importMut.isError ? extractReason(importMut.error) : null;
  const notConfigured =
    searchError?.notConfigured || importError?.notConfigured;

  return (
    <Dialog open={open} onOpenChange={(v) => !importMut.isPending && onOpenChange(v)}>
      <DialogContent className="sm:max-w-3xl">
        <DialogHeader>
          <DialogTitle>Import from Confluence</DialogTitle>
          <DialogDescription>
            Search for pages and add them to this project. By default children are included.
          </DialogDescription>
        </DialogHeader>

        {notConfigured ? (
          <div className="rounded-lg border border-dashed p-6 text-sm text-muted-foreground">
            <p className="font-medium text-foreground">Confluence is not configured</p>
            <p className="mt-1">
              Set <code>CONFLUENCE_BASE_URL</code>, <code>CONFLUENCE_EMAIL</code>,{" "}
              and <code>CONFLUENCE_API_TOKEN</code> in <code>server/.env</code>, then
              restart the server.
            </p>
          </div>
        ) : (
          <div className="min-w-0 space-y-3">
            <Input
              autoFocus
              placeholder="Search Confluence pages…"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
            />

            <div className="min-w-0 rounded-lg border">
              <div className="px-3 py-1.5 text-[10px] uppercase tracking-wide text-muted-foreground border-b">
                Results
              </div>
              <div className="max-h-64 min-w-0 overflow-auto">
                {debouncedQuery.trim().length < 2 && (
                  <div className="p-3 text-xs text-muted-foreground">
                    Type at least 2 characters to search.
                  </div>
                )}
                {search.isLoading && debouncedQuery.trim().length >= 2 && (
                  <div className="p-3 text-xs text-muted-foreground">Searching…</div>
                )}
                {search.isError && !searchError?.notConfigured && (
                  <div className="p-3 text-xs text-red-600">
                    {searchError?.message ?? "Search failed"}
                  </div>
                )}
                {search.isSuccess && search.data.length === 0 && (
                  <div className="p-3 text-xs text-muted-foreground">No results.</div>
                )}
                {search.data?.map((r) => {
                  const already = selectedIds.has(r.id);
                  return (
                    <button
                      key={r.id}
                      type="button"
                      disabled={already}
                      onClick={() => addResult(r)}
                      className={`flex w-full items-start gap-2 border-b px-3 py-2 text-left text-sm last:border-b-0 transition-colors ${
                        already ? "opacity-50" : "hover:bg-muted/50"
                      }`}
                    >
                      <div className="min-w-0 flex-1">
                        <div className="truncate font-medium">{r.title}</div>
                        {r.spaceName && (
                          <div className="text-xs text-muted-foreground">{r.spaceName}</div>
                        )}
                        {r.excerpt && (
                          <div className="mt-0.5 line-clamp-2 text-xs text-muted-foreground/80">
                            {r.excerpt}
                          </div>
                        )}
                      </div>
                      <span className="shrink-0 text-xs text-muted-foreground">
                        {already ? "Added" : "+ Add"}
                      </span>
                    </button>
                  );
                })}
              </div>
            </div>

            <div className="min-w-0 rounded-lg border">
              <div className="flex items-center justify-between px-3 py-1.5 border-b">
                <span className="text-[10px] uppercase tracking-wide text-muted-foreground">
                  Selected ({selected.length})
                </span>
              </div>
              <div className="max-h-64 min-w-0 overflow-auto">
                {selected.length === 0 ? (
                  <div className="p-3 text-xs text-muted-foreground italic">
                    Click a result above to add it here.
                  </div>
                ) : (
                  selected.map((s) => (
                    <div
                      key={s.pageId}
                      className="flex items-start gap-2 border-b px-3 py-2 text-sm last:border-b-0"
                    >
                      <div className="min-w-0 flex-1">
                        <div className="truncate font-medium">{s.title}</div>
                        {s.spaceName && (
                          <div className="text-xs text-muted-foreground">{s.spaceName}</div>
                        )}
                        <label className="mt-1 flex cursor-pointer items-center gap-2 text-xs">
                          <Checkbox
                            checked={s.includeChildren}
                            onCheckedChange={() => toggleChildren(s.pageId)}
                          />
                          Include children
                        </label>
                      </div>
                      <Button
                        type="button"
                        variant="ghost"
                        size="xs"
                        onClick={() => removeSelected(s.pageId)}
                      >
                        Remove
                      </Button>
                    </div>
                  ))
                )}
              </div>
            </div>

            {importError && !importError.notConfigured && (
              <p className="text-xs text-red-600">{importError.message}</p>
            )}
          </div>
        )}

        <DialogFooter>
          <Button
            type="button"
            variant="outline"
            onClick={() => onOpenChange(false)}
            disabled={importMut.isPending}
          >
            Cancel
          </Button>
          <Button
            type="button"
            onClick={handleImport}
            disabled={selected.length === 0 || importMut.isPending || !!notConfigured}
          >
            {importMut.isPending
              ? "Starting…"
              : `Import ${selected.length || ""}`.trim()}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
