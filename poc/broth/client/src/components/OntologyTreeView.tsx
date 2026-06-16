import { useMemo, useState } from "react";
import {
  ttlToTree,
  type TreeClassNode,
  type TreePropertyInfo,
  type SourceRef,
} from "../lib/ttl-to-tree";
import { Checkbox } from "@/components/ui/checkbox";
import { Label } from "@/components/ui/label";
import { useOntologyProvenance } from "../lib/queries";

const KIND_COLOR: Record<TreePropertyInfo["kind"], string> = {
  object: "bg-amber-500",
  datatype: "bg-sky-500",
  property: "bg-amber-500",
};

function SourcesInline({
  sources,
  onSourceClick,
}: {
  sources: SourceRef[];
  onSourceClick?: (documentId: string, highlight?: string) => void;
}) {
  if (sources.length === 0) return null;
  return (
    <span className="text-[11px] text-muted-foreground ml-2">
      —{" "}
      {sources.map((s, i) => {
        const title =
          s.sentences.length > 0 ? s.sentences.join("\n\n") : s.filename;
        const clickable = !!(onSourceClick && s.documentId);
        return (
          <span key={s.filename}>
            {i > 0 && ", "}
            {clickable ? (
              <button
                type="button"
                title={title}
                onClick={() =>
                  onSourceClick!(s.documentId!, s.sentences[0])
                }
                className="underline decoration-dotted hover:text-foreground cursor-pointer"
              >
                {s.filename}
              </button>
            ) : (
              <span title={title} className="underline decoration-dotted">
                {s.filename}
              </span>
            )}
          </span>
        );
      })}
    </span>
  );
}

function PropertyRow({
  prop,
  showSources,
  onSourceClick,
}: {
  prop: TreePropertyInfo;
  showSources: boolean;
  onSourceClick?: (documentId: string, highlight?: string) => void;
}) {
  return (
    <li className="flex items-center gap-2 text-xs">
      <span className={`inline-block h-2 w-2 rounded-full ${KIND_COLOR[prop.kind]}`} />
      <span className="font-mono">{prop.label}</span>
      {prop.range && (
        <span className="text-muted-foreground">→ {prop.range}</span>
      )}
      {showSources && prop.sources && (
        <SourcesInline sources={prop.sources} onSourceClick={onSourceClick} />
      )}
    </li>
  );
}

function ClassNode({
  node,
  showSources,
  onSourceClick,
}: {
  node: TreeClassNode;
  showSources: boolean;
  onSourceClick?: (documentId: string, highlight?: string) => void;
}) {
  return (
    <li>
      <div className="flex items-center gap-2">
        <span className="inline-block h-2.5 w-2.5 rounded-full bg-indigo-500" />
        <span className="font-medium font-mono text-sm">{node.label}</span>
        {showSources && node.sources && (
          <SourcesInline sources={node.sources} onSourceClick={onSourceClick} />
        )}
      </div>
      {(node.properties.length > 0 || node.children.length > 0) && (
        <ul className="mt-1 ml-4 border-l border-border pl-4 space-y-1">
          {node.properties.map((prop) => (
            <PropertyRow
              key={prop.uri}
              prop={prop}
              showSources={showSources}
              onSourceClick={onSourceClick}
            />
          ))}
          {node.children.map((child) => (
            <ClassNode
              key={child.uri}
              node={child}
              showSources={showSources}
              onSourceClick={onSourceClick}
            />
          ))}
        </ul>
      )}
    </li>
  );
}

export function OntologyTreeView({
  ttl,
  ontologyId,
  onSourceClick,
}: {
  ttl: string;
  ontologyId?: string;
  onSourceClick?: (documentId: string, highlight?: string) => void;
}) {
  const [showSources, setShowSources] = useState(false);
  const { data: provenance } = useOntologyProvenance(ontologyId);

  const tree = useMemo(() => ttlToTree(ttl, provenance), [ttl, provenance]);

  if (tree.roots.length === 0 && tree.orphanProperties.length === 0) {
    return (
      <p className="p-6 text-sm text-muted-foreground">
        No classes or properties found.
      </p>
    );
  }

  return (
    <div className="p-4 text-sm">
      <label className="flex items-center gap-2 mb-3 cursor-pointer">
        <Checkbox
          checked={showSources}
          onCheckedChange={(v) => setShowSources(v === true)}
        />
        <Label className="text-xs cursor-pointer">Display sources</Label>
      </label>

      {tree.roots.length > 0 && (
        <ul className="space-y-2">
          {tree.roots.map((root) => (
            <ClassNode
              key={root.uri}
              node={root}
              showSources={showSources}
              onSourceClick={onSourceClick}
            />
          ))}
        </ul>
      )}

      {tree.orphanProperties.length > 0 && (
        <div className="mt-6">
          <div className="flex items-center gap-2 mb-2">
            <span className="inline-block h-2.5 w-2.5 rounded-full bg-muted-foreground" />
            <span className="font-medium text-sm text-muted-foreground">
              Unscoped properties
            </span>
          </div>
          <ul className="ml-4 border-l border-border pl-4 space-y-1">
            {tree.orphanProperties.map((prop) => (
              <PropertyRow
                key={prop.uri}
                prop={prop}
                showSources={showSources}
                onSourceClick={onSourceClick}
              />
            ))}
          </ul>
        </div>
      )}
    </div>
  );
}
