import { useMemo, useState } from "react";
import { useCollibraGlossaries } from "../lib/queries";
import type { CollibraSelection } from "../lib/types";
import { Input } from "@/components/ui/input";
import { Checkbox } from "@/components/ui/checkbox";
import { Badge } from "@/components/ui/badge";

interface Props {
  selections: CollibraSelection[];
  onSelectionChange: (next: CollibraSelection[]) => void;
}

function extractReason(err: unknown): { message: string; notConfigured: boolean } {
  const reason = (err as { reason?: string } | undefined)?.reason;
  const message = err instanceof Error ? err.message : String(err);
  return { message, notConfigured: reason === "not_configured" };
}

export function CollibraSourcePicker({ selections, onSelectionChange }: Props) {
  const glossaries = useCollibraGlossaries();
  const [filter, setFilter] = useState("");

  const selectedIds = useMemo(
    () => new Set(selections.map((s) => s.glossaryId)),
    [selections]
  );

  const filtered = useMemo(() => {
    const list = glossaries.data ?? [];
    const q = filter.trim().toLowerCase();
    if (!q) return list;
    return list.filter(
      (g) =>
        g.name.toLowerCase().includes(q) ||
        (g.description ?? "").toLowerCase().includes(q)
    );
  }, [glossaries.data, filter]);

  if (glossaries.isError) {
    const { message, notConfigured } = extractReason(glossaries.error);
    return (
      <div className="rounded-lg border border-dashed p-6 text-sm text-muted-foreground">
        {notConfigured ? (
          <>
            <p className="font-medium text-foreground">Collibra is not configured</p>
            <p className="mt-1">
              Set <code>COLLIBRA_BASE_URL</code> and either{" "}
              <code>COLLIBRA_OAUTH_CLIENT_ID</code>+<code>COLLIBRA_OAUTH_CLIENT_SECRET</code>{" "}
              or <code>COLLIBRA_USERNAME</code>+<code>COLLIBRA_PASSWORD</code> in{" "}
              <code>server/.env</code>, then restart the server.
            </p>
          </>
        ) : (
          <>
            <p className="font-medium text-foreground">Failed to load Collibra glossaries</p>
            <p className="mt-1">{message}</p>
          </>
        )}
      </div>
    );
  }

  if (glossaries.isLoading) {
    return (
      <div className="rounded-lg border p-6 text-sm text-muted-foreground">
        Loading glossaries from Collibra…
      </div>
    );
  }

  function toggleGlossary(glossary: { id: string; name: string }) {
    if (selectedIds.has(glossary.id)) {
      onSelectionChange(selections.filter((s) => s.glossaryId !== glossary.id));
      return;
    }
    onSelectionChange([
      ...selections,
      { glossaryId: glossary.id, glossaryName: glossary.name, assetIds: [] },
    ]);
  }

  const list = glossaries.data ?? [];

  return (
    <div className="flex min-w-0 flex-col gap-2">
      <div className="flex items-center justify-between gap-2 text-xs text-muted-foreground">
        <span>{list.length} glossaries</span>
        <span>{selections.length} selected</span>
      </div>
      <Input
        placeholder="Search glossaries…"
        value={filter}
        onChange={(e) => setFilter(e.target.value)}
      />
      <div className="max-h-80 min-w-0 overflow-auto rounded-lg border">
        {filtered.length === 0 && (
          <div className="p-4 text-xs text-muted-foreground">
            No glossaries match that search.
          </div>
        )}
        {filtered.map((g) => {
          const checked = selectedIds.has(g.id);
          return (
            <label
              key={g.id}
              className={`flex cursor-pointer items-start gap-3 border-b px-3 py-2 text-sm last:border-b-0 transition-colors ${
                checked ? "bg-muted/50" : "hover:bg-muted/40"
              }`}
            >
              <Checkbox
                className="mt-0.5"
                checked={checked}
                onCheckedChange={() => toggleGlossary(g)}
              />
              <div className="flex min-w-0 flex-1 items-start gap-2">
                <div className="min-w-0 flex-1">
                  <div className="truncate font-medium">{g.name}</div>
                  {g.description && (
                    <p className="mt-0.5 line-clamp-2 text-xs text-muted-foreground">
                      {g.description}
                    </p>
                  )}
                  {g.community && (
                    <p className="mt-0.5 truncate text-xs text-muted-foreground/70">
                      {g.community}
                    </p>
                  )}
                </div>
                <Badge variant="secondary" className="shrink-0">
                  {g.assetCount}
                </Badge>
              </div>
            </label>
          );
        })}
      </div>
    </div>
  );
}
