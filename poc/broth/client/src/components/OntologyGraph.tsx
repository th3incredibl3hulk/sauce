import CytoscapeComponent from "react-cytoscapejs";
import { ttlToGraphElements } from "../lib/ttl-to-graph";
import { useEffect, useMemo, useRef, useState } from "react";
import { Checkbox } from "@/components/ui/checkbox";
import { Label } from "@/components/ui/label";
import { useOntologyProvenance } from "../lib/queries";
import type { Core, ElementDefinition } from "cytoscape";

const NODE_COLORS: Record<string, string> = {
  class: "#6366f1",
  property: "#f59e0b",
  individual: "#10b981",
  source: "#64748b",
};

// eslint-disable-next-line @typescript-eslint/no-explicit-any
const stylesheet: any[] = [
  {
    selector: "node",
    style: {
      label: "data(label)",
      "background-color": "#6366f1",
      color: "#1f2937",
      "text-valign": "bottom",
      "text-margin-y": 4,
      "font-size": 10,
      width: 28,
      height: 28,
    },
  },
  {
    selector: 'node[nodeType="class"]',
    style: { "background-color": NODE_COLORS.class },
  },
  {
    selector: 'node[nodeType="property"]',
    style: { "background-color": NODE_COLORS.property },
  },
  {
    selector: 'node[nodeType="individual"]',
    style: { "background-color": NODE_COLORS.individual },
  },
  {
    selector: 'node[nodeType="source"]',
    style: {
      "background-color": NODE_COLORS.source,
      shape: "round-rectangle",
      width: 40,
      height: 24,
      "font-size": 9,
      "text-valign": "center",
      "text-halign": "center",
      color: "#f8fafc",
      "text-outline-color": NODE_COLORS.source,
      "text-outline-width": 0,
    },
  },
  {
    selector: "edge",
    style: {
      label: "data(label)",
      "curve-style": "bezier",
      "target-arrow-shape": "triangle",
      "font-size": 8,
      "line-color": "#cbd5e1",
      "target-arrow-color": "#94a3b8",
      color: "#64748b",
      width: 1.5,
    },
  },
  {
    selector: 'edge[edgeType="foundIn"]',
    style: {
      "line-style": "dashed",
      "line-color": "#94a3b8",
      "target-arrow-color": "#94a3b8",
      color: "#94a3b8",
      width: 1,
      "font-size": 7,
    },
  },
  {
    selector: "node.proposal-add",
    style: {
      "background-color": "#22c55e",
      "border-color": "#15803d",
      "border-width": 3,
      color: "#15803d",
    },
  },
  {
    selector: "edge.proposal-add",
    style: {
      "line-color": "#22c55e",
      "target-arrow-color": "#15803d",
      width: 3,
      color: "#15803d",
    },
  },
  {
    selector: "node.proposal-remove",
    style: {
      "background-color": "#fca5a5",
      "border-color": "#b91c1c",
      "border-width": 2,
      "border-style": "dashed",
      opacity: 0.6,
      color: "#b91c1c",
    },
  },
  {
    selector: "edge.proposal-remove",
    style: {
      "line-color": "#ef4444",
      "line-style": "dashed",
      "target-arrow-color": "#b91c1c",
      opacity: 0.6,
      color: "#b91c1c",
    },
  },
];

const NODE_TYPE_LABELS = [
  { type: "class", label: "Classes", color: "bg-indigo-500" },
  { type: "property", label: "Properties", color: "bg-amber-500" },
  { type: "individual", label: "Individuals", color: "bg-emerald-500" },
  { type: "source", label: "Sources", color: "bg-slate-500" },
] as const;

function filterElements(
  elements: ElementDefinition[],
  visibleTypes: Set<string>
): ElementDefinition[] {
  const visibleNodeIds = new Set<string>();
  for (const el of elements) {
    if (el.data.source) continue;
    if (visibleTypes.has(el.data.nodeType as string)) {
      visibleNodeIds.add(el.data.id as string);
    }
  }

  return elements.filter((el) => {
    if (el.data.source) {
      return (
        visibleNodeIds.has(el.data.source as string) &&
        visibleNodeIds.has(el.data.target as string)
      );
    }
    return visibleNodeIds.has(el.data.id as string);
  });
}

function diffElements(
  base: ElementDefinition[],
  after: ElementDefinition[]
): ElementDefinition[] {
  const baseIds = new Set(base.map((e) => e.data.id as string));
  const afterIds = new Set(after.map((e) => e.data.id as string));
  const out: ElementDefinition[] = [];
  const seen = new Set<string>();

  for (const el of after) {
    const id = el.data.id as string;
    if (seen.has(id)) continue;
    seen.add(id);
    if (!baseIds.has(id)) {
      out.push({ ...el, classes: "proposal-add" });
    } else {
      out.push(el);
    }
  }
  for (const el of base) {
    const id = el.data.id as string;
    if (seen.has(id)) continue;
    if (!afterIds.has(id)) {
      seen.add(id);
      out.push({ ...el, classes: "proposal-remove" });
    }
  }
  return out;
}

export function OntologyGraph({
  ttl,
  previewTtl,
  ontologyId,
  onSourceClick,
}: {
  ttl: string;
  previewTtl?: string | null;
  ontologyId?: string;
  onSourceClick?: (documentId: string, highlight?: string) => void;
}) {
  const { data: provenance } = useOntologyProvenance(ontologyId);
  const onSourceClickRef = useRef(onSourceClick);
  onSourceClickRef.current = onSourceClick;

  const allElements = useMemo(() => {
    const base = ttlToGraphElements(ttl, provenance);
    if (!previewTtl) return base;
    // Proposals don't carry new provenance; preview keeps source nodes from base.
    const after = ttlToGraphElements(previewTtl, provenance);
    return diffElements(base, after);
  }, [ttl, previewTtl, provenance]);

  // Sources hidden by default.
  const [visibleTypes, setVisibleTypes] = useState<Set<string>>(
    new Set(["class", "property", "individual"])
  );

  const elements = useMemo(
    () => filterElements(allElements, visibleTypes),
    [allElements, visibleTypes]
  );

  const cyRef = useRef<Core | null>(null);
  const elementsKey = useMemo(
    () =>
      elements
        .map((el) => (el.data.source ? `e:${el.data.id}` : `n:${el.data.id}`))
        .sort()
        .join("|"),
    [elements]
  );

  useEffect(() => {
    const cy = cyRef.current;
    if (!cy) return;
    cy.layout({ name: "cose", animate: true, padding: 50 } as cytoscape.LayoutOptions).run();
  }, [elementsKey]);

  function toggleType(type: string) {
    setVisibleTypes((prev) => {
      const next = new Set(prev);
      if (next.has(type)) next.delete(type);
      else next.add(type);
      return next;
    });
  }

  const counts = useMemo(() => {
    const c: Record<string, number> = { class: 0, property: 0, individual: 0, source: 0 };
    for (const el of allElements) {
      if (!el.data.source && el.data.nodeType) {
        c[el.data.nodeType as string] = (c[el.data.nodeType as string] || 0) + 1;
      }
    }
    return c;
  }, [allElements]);

  return (
    <div>
      <div className="flex items-center gap-5 border-b px-4 py-3">
        {NODE_TYPE_LABELS.map(({ type, label, color }) => (
          <label
            key={type}
            className="flex items-center gap-2 cursor-pointer"
          >
            <Checkbox
              checked={visibleTypes.has(type)}
              onCheckedChange={() => toggleType(type)}
            />
            <span className={`inline-block h-3 w-3 rounded-full ${color}`} />
            <Label className="text-xs cursor-pointer">
              {label} ({counts[type] ?? 0})
            </Label>
          </label>
        ))}
      </div>
      <CytoscapeComponent
        elements={elements}
        style={{ width: "100%", height: "600px" }}
        layout={
          { name: "cose", animate: true, padding: 50 } as cytoscape.LayoutOptions
        }
        stylesheet={stylesheet}
        cy={(cy) => {
          if (cyRef.current === cy) return;
          cyRef.current = cy;
          cy.on("tap", 'node[nodeType="source"]', (evt) => {
            const id = evt.target.id() as string;
            if (!id.startsWith("source:")) return;
            const documentId = id.slice("source:".length);
            onSourceClickRef.current?.(documentId);
          });
          cy.on("mouseover", 'node[nodeType="source"]', () => {
            const container = cy.container();
            if (container) container.style.cursor = "pointer";
          });
          cy.on("mouseout", 'node[nodeType="source"]', () => {
            const container = cy.container();
            if (container) container.style.cursor = "";
          });
        }}
      />
    </div>
  );
}
