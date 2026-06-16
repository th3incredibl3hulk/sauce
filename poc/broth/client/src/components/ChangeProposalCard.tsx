import { useState } from "react";
import { Card, CardContent } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";
import type { PendingProposal, Triple, ProposalEdit } from "../lib/types";

function localName(uri: string): string {
  if (!uri) return uri;
  if (uri.startsWith("_:")) return uri;
  const hash = uri.lastIndexOf("#");
  const slash = uri.lastIndexOf("/");
  return uri.substring(Math.max(hash, slash) + 1) || uri;
}

function formatObject(t: Triple): string {
  if (t.objectKind === "iri") return localName(t.object);
  if (t.objectKind === "bnode") return t.object;
  const langSuffix = t.language ? `@${t.language}` : "";
  const typeSuffix =
    !t.language && t.datatype ? `^^${localName(t.datatype)}` : "";
  return `"${t.object}"${langSuffix}${typeSuffix}`;
}

function TripleLine({
  triple,
  variant,
}: {
  triple: Triple;
  variant: "add" | "remove" | "from" | "to";
}) {
  const className =
    variant === "add"
      ? "text-emerald-700"
      : variant === "remove"
        ? "text-red-700 line-through decoration-red-400"
        : variant === "from"
          ? "text-red-700 line-through decoration-red-400"
          : "text-amber-700";
  return (
    <div className={`font-mono text-xs ${className}`}>
      {localName(triple.subject)}{" "}
      <span className="text-muted-foreground">{localName(triple.predicate)}</span>{" "}
      {formatObject(triple)}
    </div>
  );
}

interface Props {
  proposal: Pick<
    PendingProposal,
    "summary" | "additions" | "removals" | "edits"
  >;
  onApprove?: () => void;
  onReject?: () => void;
  isApplying?: boolean;
  isRejecting?: boolean;
  readOnly?: boolean;
}

export function ChangeProposalCard({
  proposal,
  onApprove,
  onReject,
  isApplying,
  isRejecting,
  readOnly,
}: Props) {
  const [expanded, setExpanded] = useState(false);
  const nAdd = proposal.additions.length;
  const nRem = proposal.removals.length;
  const nEdit = proposal.edits.length;

  return (
    <Card className="border-primary/40">
      <CardContent className="p-3 space-y-2">
        <div className="flex items-start justify-between gap-2">
          <div className="flex-1 min-w-0">
            <div className="text-sm font-medium">{proposal.summary}</div>
            <div className="mt-1 flex flex-wrap gap-1.5">
              {nAdd > 0 && (
                <Badge className="bg-emerald-100 text-emerald-800 hover:bg-emerald-100">
                  +{nAdd} additions
                </Badge>
              )}
              {nRem > 0 && (
                <Badge className="bg-red-100 text-red-800 hover:bg-red-100">
                  −{nRem} removals
                </Badge>
              )}
              {nEdit > 0 && (
                <Badge className="bg-amber-100 text-amber-800 hover:bg-amber-100">
                  ~{nEdit} edits
                </Badge>
              )}
            </div>
          </div>
          <Button
            variant="ghost"
            size="sm"
            onClick={() => setExpanded((e) => !e)}
          >
            {expanded ? "Hide details" : "Show details"}
          </Button>
        </div>

        {expanded && (
          <div className="space-y-2 border-t pt-2">
            {nAdd > 0 && (
              <div>
                <div className="text-xs font-semibold text-emerald-700 mb-1">
                  Additions
                </div>
                <div className="space-y-0.5">
                  {proposal.additions.map((t, i) => (
                    <TripleLine key={`a${i}`} triple={t} variant="add" />
                  ))}
                </div>
              </div>
            )}
            {nRem > 0 && (
              <div>
                <div className="text-xs font-semibold text-red-700 mb-1">
                  Removals
                </div>
                <div className="space-y-0.5">
                  {proposal.removals.map((t, i) => (
                    <TripleLine key={`r${i}`} triple={t} variant="remove" />
                  ))}
                </div>
              </div>
            )}
            {nEdit > 0 && (
              <div>
                <div className="text-xs font-semibold text-amber-700 mb-1">
                  Edits
                </div>
                <div className="space-y-1.5">
                  {proposal.edits.map((e: ProposalEdit, i) => (
                    <div key={`e${i}`} className="space-y-0.5">
                      <TripleLine triple={e.from} variant="from" />
                      <TripleLine triple={e.to} variant="to" />
                    </div>
                  ))}
                </div>
              </div>
            )}
          </div>
        )}

        {!readOnly && (
          <div className="flex justify-end gap-2 pt-1">
            <Button
              variant="outline"
              size="sm"
              onClick={onReject}
              disabled={isRejecting || isApplying}
            >
              Reject
            </Button>
            <Button
              size="sm"
              onClick={onApprove}
              disabled={isApplying || isRejecting}
            >
              {isApplying ? "Applying…" : "Approve"}
            </Button>
          </div>
        )}
      </CardContent>
    </Card>
  );
}
