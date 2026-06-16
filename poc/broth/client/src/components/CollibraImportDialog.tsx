import { useEffect, useMemo, useState } from "react";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Checkbox } from "@/components/ui/checkbox";
import { Badge } from "@/components/ui/badge";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import {
  ChevronDownIcon,
  ChevronRightIcon,
  Loader2Icon,
} from "lucide-react";
import {
  useCollibraDataProductAssets,
  useCollibraDataProducts,
  useCollibraGlossaries,
  useCollibraGlossaryAssets,
  useImportCollibraToKb,
} from "../lib/queries";
import type { CollibraKbKind, CollibraKbSelection } from "../lib/types";

interface Props {
  projectId: string;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

function extractReason(err: unknown): { message: string; notConfigured: boolean } {
  const reason = (err as { reason?: string } | undefined)?.reason;
  const message = err instanceof Error ? err.message : String(err);
  return { message, notConfigured: reason === "not_configured" };
}

interface DomainRow {
  id: string;
  name: string;
  description: string | null;
  community: string | null;
  assetCount: number;
}

interface DomainSelection {
  assetIds: Set<string> | null; // null = entire domain; Set = specific assets
  expanded: boolean;
}

function DomainAssetSubList({
  kind,
  domainId,
  selectedIds,
  onToggle,
  onSelectAll,
  onClear,
}: {
  kind: CollibraKbKind;
  domainId: string;
  selectedIds: Set<string>;
  onToggle: (assetId: string) => void;
  onSelectAll: (ids: string[]) => void;
  onClear: () => void;
}) {
  const glossaryAssets = useCollibraGlossaryAssets(
    kind === "glossary" ? domainId : null
  );
  const dpAssets = useCollibraDataProductAssets(
    kind === "data_product" ? domainId : null
  );
  const query = kind === "glossary" ? glossaryAssets : dpAssets;

  if (query.isLoading) {
    return (
      <div className="flex items-center gap-2 px-8 py-2 text-xs text-muted-foreground">
        <Loader2Icon className="h-3 w-3 animate-spin" /> Loading assets…
      </div>
    );
  }
  if (query.isError) {
    return (
      <div className="px-8 py-2 text-xs text-red-600">
        {extractReason(query.error).message}
      </div>
    );
  }
  const items = query.data?.items ?? [];
  if (items.length === 0) {
    return (
      <div className="px-8 py-2 text-xs text-muted-foreground italic">
        No assets in this domain.
      </div>
    );
  }
  const allIds = items.map((i) => i.id);
  const allChecked = allIds.every((id) => selectedIds.has(id));
  return (
    <div className="border-t bg-muted/30">
      <div className="flex items-center gap-2 px-8 py-1 text-[11px]">
        <Button
          type="button"
          size="xs"
          variant="ghost"
          onClick={() => (allChecked ? onClear() : onSelectAll(allIds))}
        >
          {allChecked ? "Clear" : "Select all"}
        </Button>
        <span className="text-muted-foreground">
          {selectedIds.size} / {items.length} selected
        </span>
      </div>
      <div className="max-h-48 overflow-auto">
        {items.map((a) => (
          <label
            key={a.id}
            className="flex cursor-pointer items-start gap-2 px-8 py-1 text-xs hover:bg-muted/50"
          >
            <Checkbox
              className="mt-0.5"
              checked={selectedIds.has(a.id)}
              onCheckedChange={() => onToggle(a.id)}
            />
            <div className="min-w-0 flex-1">
              <div className="truncate font-medium">{a.displayName}</div>
              {a.type && (
                <div className="truncate text-muted-foreground">{a.type}</div>
              )}
            </div>
          </label>
        ))}
      </div>
    </div>
  );
}

function DomainList({
  kind,
  domains,
  selections,
  setSelections,
  isLoading,
  isError,
  error,
  allowAssetSubset,
}: {
  kind: CollibraKbKind;
  domains: DomainRow[];
  selections: Map<string, DomainSelection>;
  setSelections: (m: Map<string, DomainSelection>) => void;
  isLoading: boolean;
  isError: boolean;
  error: unknown;
  allowAssetSubset: boolean;
}) {
  const [filter, setFilter] = useState("");

  if (isError) {
    return (
      <div className="rounded-lg border border-dashed p-6 text-sm text-muted-foreground">
        <p className="font-medium text-foreground">Failed to load</p>
        <p className="mt-1">{extractReason(error).message}</p>
      </div>
    );
  }
  if (isLoading) {
    return (
      <div className="rounded-lg border p-6 text-sm text-muted-foreground">
        Loading from Collibra…
      </div>
    );
  }

  const q = filter.trim().toLowerCase();
  const filtered = q
    ? domains.filter(
        (d) =>
          d.name.toLowerCase().includes(q) ||
          (d.description ?? "").toLowerCase().includes(q)
      )
    : domains;

  function update(id: string, fn: (s: DomainSelection | undefined) => DomainSelection | undefined) {
    const next = new Map(selections);
    const res = fn(next.get(id));
    if (res) next.set(id, res);
    else next.delete(id);
    setSelections(next);
  }

  function toggleDomain(d: DomainRow) {
    update(d.id, (cur) => {
      if (cur) return undefined; // deselect
      return { assetIds: null, expanded: false };
    });
  }

  function toggleExpanded(d: DomainRow) {
    update(d.id, (cur) => ({
      assetIds: cur?.assetIds ?? null,
      expanded: !(cur?.expanded ?? false),
    }));
  }

  function toggleAsset(d: DomainRow, assetId: string) {
    update(d.id, (cur) => {
      const ids = new Set(cur?.assetIds ?? []);
      if (ids.has(assetId)) ids.delete(assetId);
      else ids.add(assetId);
      return { assetIds: ids, expanded: true };
    });
  }

  function selectAllAssets(d: DomainRow, ids: string[]) {
    update(d.id, () => ({ assetIds: new Set(ids), expanded: true }));
  }

  function clearAssets(d: DomainRow) {
    update(d.id, () => undefined);
  }

  const isDataProduct = kind === "data_product";

  return (
    <div className="flex min-w-0 flex-col gap-2">
      <div className="flex items-center justify-end gap-2 text-xs text-muted-foreground">
        <span>{selections.size} selected</span>
      </div>
      <Input
        placeholder="Search…"
        value={filter}
        onChange={(e) => setFilter(e.target.value)}
      />
      <div className="max-h-96 min-w-0 overflow-auto rounded-lg border">
        {filtered.length === 0 && (
          <div className="p-4 text-xs text-muted-foreground">No domains.</div>
        )}
        {filtered.map((d) => {
          const sel = selections.get(d.id);
          const checked = !!sel;
          const expanded = sel?.expanded ?? false;
          const subsetCount = sel?.assetIds ? sel.assetIds.size : null;
          const primaryLabel = d.name;
          const subtitle = isDataProduct
            ? `${d.assetCount} data product${d.assetCount === 1 ? "" : "s"}`
            : null;
          return (
            <div key={d.id} className="border-b last:border-b-0">
              <div
                className={`flex items-start gap-3 px-3 py-2 text-sm transition-colors ${
                  checked ? "bg-muted/50" : "hover:bg-muted/40"
                }`}
              >
                {!isDataProduct && (
                  <Checkbox
                    className="mt-0.5 shrink-0"
                    checked={checked}
                    onCheckedChange={() => toggleDomain(d)}
                  />
                )}
                <button
                  type="button"
                  className="flex min-w-0 flex-1 items-start gap-2 text-left"
                  onClick={() => {
                    if (allowAssetSubset) toggleExpanded(d);
                    else toggleDomain(d);
                  }}
                >
                  {allowAssetSubset && (
                    <span className="mt-0.5 shrink-0 text-muted-foreground">
                      {expanded ? (
                        <ChevronDownIcon className="h-3.5 w-3.5" />
                      ) : (
                        <ChevronRightIcon className="h-3.5 w-3.5" />
                      )}
                    </span>
                  )}
                  <div className="min-w-0 flex-1">
                    <div className="truncate font-medium">{primaryLabel}</div>
                    {subtitle && (
                      <p className="mt-0.5 truncate text-xs text-muted-foreground">
                        {subtitle}
                      </p>
                    )}
                    {d.description && (
                      <p className="mt-0.5 line-clamp-2 break-words text-xs text-muted-foreground">
                        {d.description}
                      </p>
                    )}
                    {d.community && (
                      <p className="mt-0.5 truncate text-xs text-muted-foreground/70">
                        {d.community}
                      </p>
                    )}
                  </div>
                  {!isDataProduct && (
                    <div className="flex shrink-0 flex-col items-end gap-1">
                      <Badge variant="secondary">{d.assetCount}</Badge>
                      {subsetCount !== null && (
                        <span className="text-[10px] text-muted-foreground">
                          {subsetCount} selected
                        </span>
                      )}
                    </div>
                  )}
                </button>
                {isDataProduct && (
                  <Checkbox
                    className="mt-0.5 shrink-0"
                    checked={checked}
                    onCheckedChange={() => toggleDomain(d)}
                  />
                )}
              </div>
              {allowAssetSubset && expanded && (
                <DomainAssetSubList
                  kind={kind}
                  domainId={d.id}
                  selectedIds={sel?.assetIds ?? new Set()}
                  onToggle={(id) => toggleAsset(d, id)}
                  onSelectAll={(ids) => selectAllAssets(d, ids)}
                  onClear={() => clearAssets(d)}
                />
              )}
            </div>
          );
        })}
      </div>
    </div>
  );
}

export function CollibraImportDialog({ projectId, open, onOpenChange }: Props) {
  const glossaries = useCollibraGlossaries();
  const dataProducts = useCollibraDataProducts();
  const importMut = useImportCollibraToKb(projectId);

  const [tab, setTab] = useState<CollibraKbKind>("glossary");
  const [glossarySel, setGlossarySel] = useState<Map<string, DomainSelection>>(
    new Map()
  );
  const [dpSel, setDpSel] = useState<Map<string, DomainSelection>>(new Map());

  useEffect(() => {
    if (!open) {
      setGlossarySel(new Map());
      setDpSel(new Map());
      setTab("glossary");
      importMut.reset();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open]);

  const glossaryNotConfigured =
    glossaries.isError && extractReason(glossaries.error).notConfigured;
  const dpNotConfigured =
    dataProducts.isError && extractReason(dataProducts.error).notConfigured;
  const notConfigured = glossaryNotConfigured && dpNotConfigured;

  const glossaryRows: DomainRow[] = useMemo(
    () =>
      (glossaries.data ?? []).map((g) => ({
        id: g.id,
        name: g.name,
        description: g.description,
        community: g.community,
        assetCount: g.assetCount,
      })),
    [glossaries.data]
  );
  const dpRows: DomainRow[] = useMemo(
    () =>
      (dataProducts.data ?? []).map((g) => ({
        id: g.id,
        name: g.name,
        description: g.description,
        community: g.community,
        assetCount: g.assetCount,
      })),
    [dataProducts.data]
  );

  const totalSelected = glossarySel.size + dpSel.size;

  async function handleImport() {
    const tasks: Array<Promise<unknown>> = [];

    function buildSelections(
      selMap: Map<string, DomainSelection>,
      rows: DomainRow[]
    ): CollibraKbSelection[] {
      const byId = new Map(rows.map((r) => [r.id, r]));
      const out: CollibraKbSelection[] = [];
      for (const [domainId, s] of selMap) {
        const row = byId.get(domainId);
        if (!row) continue;
        const assetIds =
          s.assetIds && s.assetIds.size > 0 ? Array.from(s.assetIds) : undefined;
        out.push({
          domainId,
          domainName: row.name,
          assetIds,
        });
      }
      return out;
    }

    const gSel = buildSelections(glossarySel, glossaryRows);
    const dSel = buildSelections(dpSel, dpRows);
    if (gSel.length > 0) {
      tasks.push(
        importMut.mutateAsync({ source: "glossary", selections: gSel })
      );
    }
    if (dSel.length > 0) {
      tasks.push(
        importMut.mutateAsync({ source: "data_product", selections: dSel })
      );
    }
    await Promise.all(tasks);
    onOpenChange(false);
  }

  const importError = importMut.isError ? extractReason(importMut.error) : null;

  return (
    <Dialog open={open} onOpenChange={(v) => !importMut.isPending && onOpenChange(v)}>
      <DialogContent className="sm:max-w-3xl overflow-hidden [&>*]:min-w-0">
        <DialogHeader>
          <DialogTitle>Import from Collibra</DialogTitle>
          <DialogDescription>
            Pick glossaries or data-product domains. Expand a row to choose
            specific assets, or leave unexpanded to import the whole domain.
          </DialogDescription>
        </DialogHeader>

        {notConfigured ? (
          <div className="rounded-lg border border-dashed p-6 text-sm text-muted-foreground">
            <p className="font-medium text-foreground">
              Collibra is not configured
            </p>
            <p className="mt-1">
              Set <code>COLLIBRA_BASE_URL</code> and either{" "}
              <code>COLLIBRA_OAUTH_CLIENT_ID</code>+
              <code>COLLIBRA_OAUTH_CLIENT_SECRET</code> or{" "}
              <code>COLLIBRA_USERNAME</code>+<code>COLLIBRA_PASSWORD</code> in{" "}
              <code>server/.env</code>, then restart the server.
            </p>
          </div>
        ) : (
          <Tabs value={tab} onValueChange={(v) => setTab(v as CollibraKbKind)}>
            <TabsList>
              <TabsTrigger value="glossary">Glossary</TabsTrigger>
              <TabsTrigger value="data_product">Data Product</TabsTrigger>
            </TabsList>
            <TabsContent value="glossary">
              <DomainList
                kind="glossary"
                domains={glossaryRows}
                selections={glossarySel}
                setSelections={setGlossarySel}
                isLoading={glossaries.isLoading}
                isError={glossaries.isError && !glossaryNotConfigured}
                error={glossaries.error}
                allowAssetSubset={false}
              />
            </TabsContent>
            <TabsContent value="data_product">
              <DomainList
                kind="data_product"
                domains={dpRows}
                selections={dpSel}
                setSelections={setDpSel}
                isLoading={dataProducts.isLoading}
                isError={dataProducts.isError && !dpNotConfigured}
                error={dataProducts.error}
                allowAssetSubset={true}
              />
            </TabsContent>
          </Tabs>
        )}

        {importError && !importError.notConfigured && (
          <p className="text-xs text-red-600">{importError.message}</p>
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
            disabled={
              totalSelected === 0 || importMut.isPending || !!notConfigured
            }
          >
            {importMut.isPending
              ? "Starting…"
              : `Import ${totalSelected || ""}`.trim()}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
