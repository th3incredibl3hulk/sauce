import { useState } from "react";
import { Card, CardContent } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";
import { ChangeProposalCard } from "./ChangeProposalCard";
import { useOntologyHistory } from "../lib/queries";
import type { AppliedChangeSet } from "../lib/types";

function formatTokens(n: number): string {
  if (n >= 1000) return `${(n / 1000).toFixed(1)}K`;
  return String(n);
}

function estimateCost(input: number, output: number): string {
  const cost = (input / 1_000_000) * 3 + (output / 1_000_000) * 15;
  return cost < 0.01 ? "<$0.01" : `$${cost.toFixed(3)}`;
}

function relativeTime(iso: string): string {
  const diffMs = Date.now() - new Date(iso).getTime();
  const min = Math.floor(diffMs / 60000);
  if (min < 1) return "just now";
  if (min < 60) return `${min}m ago`;
  const h = Math.floor(min / 60);
  if (h < 24) return `${h}h ago`;
  return new Date(iso).toLocaleDateString();
}

interface Props {
  ontologyId: string;
  onOpenConversation?: (conversationId: string) => void;
}

export function OntologyChangeHistory({
  ontologyId,
  onOpenConversation,
}: Props) {
  const { data } = useOntologyHistory(ontologyId);
  const [expandedId, setExpandedId] = useState<string | null>(null);

  if (!data || data.length === 0) return null;

  return (
    <section className="mt-6">
      <h3 className="text-sm font-semibold tracking-tight mb-2">
        Change history
      </h3>
      <div className="space-y-2">
        {data.map((entry: AppliedChangeSet) => {
          const isOpen = expandedId === entry.id;
          const counts =
            entry.additions.length +
            entry.removals.length +
            entry.edits.length;
          return (
            <Card key={entry.id}>
              <CardContent className="p-3 space-y-2">
                <div className="flex items-start justify-between gap-2">
                  <div className="flex-1 min-w-0">
                    <div className="text-sm font-medium">{entry.summary}</div>
                    <div className="mt-1 flex flex-wrap items-center gap-1.5 text-xs text-muted-foreground">
                      <span>{relativeTime(entry.appliedAt)}</span>
                      <span>·</span>
                      <span>{counts} changes</span>
                      <Badge variant="secondary" className="text-[10px]">
                        {formatTokens(entry.inputTokens)} in
                      </Badge>
                      <Badge variant="secondary" className="text-[10px]">
                        {formatTokens(entry.outputTokens)} out
                      </Badge>
                      <Badge variant="default" className="text-[10px]">
                        {estimateCost(entry.inputTokens, entry.outputTokens)}
                      </Badge>
                    </div>
                  </div>
                  <div className="flex gap-1">
                    {entry.conversationId && onOpenConversation && (
                      <Button
                        variant="ghost"
                        size="sm"
                        onClick={() =>
                          onOpenConversation(entry.conversationId!)
                        }
                      >
                        Open conversation
                      </Button>
                    )}
                    <Button
                      variant="ghost"
                      size="sm"
                      onClick={() => setExpandedId(isOpen ? null : entry.id)}
                    >
                      {isOpen ? "Hide" : "Details"}
                    </Button>
                  </div>
                </div>
                {isOpen && (
                  <ChangeProposalCard
                    proposal={{
                      summary: entry.summary,
                      additions: entry.additions,
                      removals: entry.removals,
                      edits: entry.edits,
                    }}
                    readOnly
                  />
                )}
              </CardContent>
            </Card>
          );
        })}
      </div>
    </section>
  );
}
