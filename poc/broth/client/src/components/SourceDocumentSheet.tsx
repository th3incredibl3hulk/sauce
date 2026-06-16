import { useEffect, useMemo, useRef, useState } from "react";
import { XIcon } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { useDocument } from "../lib/queries";

function escapeRegExp(s: string) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function Highlighted({ text, query }: { text: string; query: string }) {
  if (!query) return <>{text}</>;
  const re = new RegExp(escapeRegExp(query), "gi");
  const parts: (string | { match: string })[] = [];
  let last = 0;
  for (const m of text.matchAll(re)) {
    const start = m.index ?? 0;
    if (start > last) parts.push(text.slice(last, start));
    parts.push({ match: m[0] });
    last = start + m[0].length;
  }
  if (last < text.length) parts.push(text.slice(last));
  return (
    <>
      {parts.map((p, i) =>
        typeof p === "string" ? (
          p
        ) : (
          <mark
            key={i}
            className="bg-yellow-200 text-foreground rounded px-0.5"
          >
            {p.match}
          </mark>
        )
      )}
    </>
  );
}

export function SourceDocumentSheet({
  documentId,
  highlight,
  onClose,
}: {
  documentId: string | null;
  highlight?: string;
  onClose: () => void;
}) {
  const { data, isLoading, error } = useDocument(documentId);
  const [query, setQuery] = useState("");
  const contentRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    setQuery(highlight ?? "");
  }, [documentId, highlight]);

  useEffect(() => {
    if (!data?.content || !highlight) return;
    const mark = contentRef.current?.querySelector("mark");
    mark?.scrollIntoView({ block: "center", behavior: "smooth" });
  }, [data?.content, highlight, documentId]);

  useEffect(() => {
    if (!documentId) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") onClose();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [documentId, onClose]);

  const matchCount = useMemo(() => {
    if (!query || !data?.content) return 0;
    const re = new RegExp(escapeRegExp(query), "gi");
    return (data.content.match(re) ?? []).length;
  }, [query, data?.content]);

  if (!documentId) return null;

  return (
    <>
      <div
        className="fixed inset-0 bg-black/30 z-40"
        onClick={onClose}
        aria-hidden
      />
      <aside className="fixed top-0 right-0 z-50 flex h-dvh w-full max-w-[560px] flex-col border-l bg-background shadow-lg">
        <div className="flex items-center justify-between gap-2 border-b p-3">
          <div className="min-w-0 flex-1">
            <div className="truncate font-medium text-sm">
              {data?.originalName ?? (isLoading ? "Loading…" : "Document")}
            </div>
            {data && (
              <div className="text-xs text-muted-foreground">
                {(data.sizeBytes / 1024).toFixed(1)} KB
              </div>
            )}
          </div>
          <Button
            type="button"
            variant="ghost"
            size="icon-sm"
            onClick={onClose}
            aria-label="Close"
          >
            <XIcon />
          </Button>
        </div>

        <div className="border-b p-3 flex items-center gap-2">
          <Input
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder="Search in document…"
            className="h-8"
          />
          {query && (
            <span className="text-xs text-muted-foreground whitespace-nowrap">
              {matchCount} match{matchCount === 1 ? "" : "es"}
            </span>
          )}
        </div>

        <div ref={contentRef} className="flex-1 overflow-auto p-4">
          {isLoading && (
            <p className="text-sm text-muted-foreground">Loading…</p>
          )}
          {error && (
            <p className="text-sm text-destructive">
              {error instanceof Error ? error.message : String(error)}
            </p>
          )}
          {data && (
            <pre className="whitespace-pre-wrap break-words font-mono text-xs leading-relaxed">
              <Highlighted text={data.content ?? ""} query={query} />
            </pre>
          )}
        </div>
      </aside>
    </>
  );
}
