import { useMemo, useState } from "react";
import type { Fact, ProjectDetail } from "../lib/types";
import {
  useAddFact,
  useDeleteFact,
  useFacts,
  useUpdateFact,
} from "../lib/queries";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Textarea } from "@/components/ui/textarea";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";

type Filter = "all" | "ready" | "suggested";

function FactRow({
  projectId,
  fact,
}: {
  projectId: string;
  fact: Fact;
}) {
  const update = useUpdateFact(projectId);
  const del = useDeleteFact(projectId);
  return (
    <TableRow>
      <TableCell className="align-top">{fact.text}</TableCell>
      <TableCell className="align-top">
        <Badge variant={fact.status === "ready" ? "default" : "secondary"}>
          {fact.status}
        </Badge>
      </TableCell>
      <TableCell className="align-top">
        <Badge variant="outline">{fact.origin}</Badge>
      </TableCell>
      <TableCell className="text-right align-top space-x-1">
        {fact.status === "suggested" && (
          <Button
            size="sm"
            variant="outline"
            disabled={update.isPending}
            onClick={() =>
              update.mutate({ factId: fact.id, status: "ready" })
            }
          >
            Approve
          </Button>
        )}
        <Button
          size="sm"
          variant="ghost"
          disabled={del.isPending}
          onClick={() => {
            if (confirm("Delete this fact?")) del.mutate(fact.id);
          }}
        >
          Delete
        </Button>
      </TableCell>
    </TableRow>
  );
}

function AddFactForm({ projectId }: { projectId: string }) {
  const [text, setText] = useState("");
  const add = useAddFact(projectId);
  return (
    <form
      className="flex items-start gap-2"
      onSubmit={(e) => {
        e.preventDefault();
        const trimmed = text.trim();
        if (!trimmed) return;
        add.mutate(
          { text: trimmed },
          { onSuccess: () => setText("") }
        );
      }}
    >
      <Textarea
        value={text}
        onChange={(e) => setText(e.target.value)}
        rows={2}
        placeholder="Add a fact in plain English, e.g. 'Release managers own the release calendar.'"
        className="flex-1"
      />
      <Button type="submit" disabled={!text.trim() || add.isPending}>
        {add.isPending ? "Adding…" : "Add fact"}
      </Button>
    </form>
  );
}

export function ProjectFactsPanel({ project }: { project: ProjectDetail }) {
  const { data: facts, isLoading } = useFacts(project.id);
  const [filter, setFilter] = useState<Filter>("all");

  const visible = useMemo(() => {
    if (!facts) return [];
    if (filter === "all") return facts;
    return facts.filter((f) => f.status === filter);
  }, [facts, filter]);

  return (
    <Card>
      <CardHeader>
        <CardTitle className="text-base">Facts</CardTitle>
        <p className="text-xs text-muted-foreground mt-1">
          Plain-English assertions about this project. Facts are used as
          context — ready facts are BM25-indexed and surface in{" "}
          <code className="text-[11px]">search_context</code>. Admins create
          ready facts here; agents can suggest new ones via the{" "}
          <code className="text-[11px]">suggest_fact</code> MCP tool.
        </p>
      </CardHeader>
      <CardContent className="space-y-4">
        <AddFactForm projectId={project.id} />

        <div className="flex items-center gap-2 text-xs">
          <span className="text-muted-foreground">Filter:</span>
          {(["all", "ready", "suggested"] as const).map((f) => (
            <button
              key={f}
              type="button"
              className={
                "rounded border px-2 py-0.5 " +
                (filter === f ? "bg-primary text-primary-foreground" : "")
              }
              onClick={() => setFilter(f)}
            >
              {f}
            </button>
          ))}
          {facts && (
            <span className="text-muted-foreground ml-auto">
              {visible.length} of {facts.length}
            </span>
          )}
        </div>

        {isLoading ? (
          <div className="text-xs text-muted-foreground">Loading…</div>
        ) : !facts || facts.length === 0 ? (
          <div className="rounded border border-dashed p-6 text-center text-sm text-muted-foreground">
            No facts yet. Add one above.
          </div>
        ) : (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Fact</TableHead>
                <TableHead>Status</TableHead>
                <TableHead>Origin</TableHead>
                <TableHead className="text-right">Actions</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {visible.map((f) => (
                <FactRow key={f.id} projectId={project.id} fact={f} />
              ))}
            </TableBody>
          </Table>
        )}
      </CardContent>
    </Card>
  );
}
