import { useState } from "react";
import { useMcpLogs } from "../lib/queries";
import { Badge } from "@/components/ui/badge";
import {
  Table,
  TableHeader,
  TableBody,
  TableHead,
  TableRow,
  TableCell,
} from "@/components/ui/table";
import { Button } from "@/components/ui/button";
import { ChevronDownIcon, ChevronRightIcon } from "lucide-react";

function formatDuration(ms: number) {
  if (ms < 1000) return `${ms} ms`;
  return `${(ms / 1000).toFixed(2)} s`;
}

function formatTime(iso: string) {
  return new Date(iso).toLocaleString();
}

export function ProjectHistoryPanel({ projectId }: { projectId: string }) {
  const { data: logs, isLoading } = useMcpLogs(projectId);
  const [openId, setOpenId] = useState<string | null>(null);

  if (isLoading) {
    return <div className="text-sm text-muted-foreground">Loading…</div>;
  }
  if (!logs || logs.length === 0) {
    return (
      <div className="rounded-lg border border-dashed p-6 text-sm text-muted-foreground">
        No MCP calls yet. Tool calls (<code className="font-mono">search_context</code>,{" "}
        <code className="font-mono">suggest_fact</code>) and in-app searches will show up here.
      </div>
    );
  }

  return (
    <div className="rounded-lg border overflow-hidden">
      <Table>
        <TableHeader>
          <TableRow>
            <TableHead className="w-8" />
            <TableHead>Time</TableHead>
            <TableHead>Tool</TableHead>
            <TableHead>Query</TableHead>
            <TableHead className="text-right">Duration</TableHead>
            <TableHead className="text-right">Hits</TableHead>
            <TableHead>Status</TableHead>
          </TableRow>
        </TableHeader>
        <TableBody>
          {logs.map((log) => {
            const open = openId === log.id;
            const query = (log.args as Record<string, unknown>)?.query ?? "";
            const result = log.result as
              | {
                  kb?: unknown[];
                  ontology?: unknown[] | null;
                  hits?: unknown[] | null;
                }
              | null;
            const hitsCount = (() => {
              if (!result) return 0;
              if (Array.isArray(result.hits)) return result.hits.length;
              const kb = Array.isArray(result.kb) ? result.kb.length : 0;
              const ont = Array.isArray(result.ontology)
                ? result.ontology.length
                : 0;
              return kb + ont;
            })();
            return (
              <>
                <TableRow
                  key={log.id}
                  className="cursor-pointer"
                  onClick={() => setOpenId(open ? null : log.id)}
                >
                  <TableCell>
                    <Button variant="ghost" size="icon-sm">
                      {open ? (
                        <ChevronDownIcon className="h-4 w-4" />
                      ) : (
                        <ChevronRightIcon className="h-4 w-4" />
                      )}
                    </Button>
                  </TableCell>
                  <TableCell className="text-xs font-mono">
                    {formatTime(log.createdAt)}
                  </TableCell>
                  <TableCell>
                    <code className="text-xs">{log.toolName}</code>
                  </TableCell>
                  <TableCell className="max-w-[320px] truncate text-xs">
                    {String(query)}
                  </TableCell>
                  <TableCell className="text-right text-xs font-mono">
                    {formatDuration(log.durationMs)}
                  </TableCell>
                  <TableCell className="text-right text-xs font-mono">
                    {log.errorMessage ? "—" : `${hitsCount} hit${hitsCount === 1 ? "" : "s"}`}
                  </TableCell>
                  <TableCell>
                    {log.errorMessage ? (
                      <Badge variant="destructive">error</Badge>
                    ) : (
                      <Badge variant="secondary">ok</Badge>
                    )}
                  </TableCell>
                </TableRow>
                {open && (
                  <TableRow key={`${log.id}-body`} className="bg-muted/20">
                    <TableCell colSpan={7} className="p-0">
                      <div className="grid grid-cols-2 gap-4 p-4 text-xs">
                        <div>
                          <div className="font-medium mb-1">Arguments</div>
                          <pre className="whitespace-pre-wrap font-mono bg-background rounded border p-2 text-[11px]">
                            {JSON.stringify(log.args, null, 2)}
                          </pre>
                        </div>
                        <div>
                          <div className="font-medium mb-1">
                            {log.errorMessage ? "Error" : "Result"}
                          </div>
                          <pre className="whitespace-pre-wrap font-mono bg-background rounded border p-2 text-[11px] max-h-96 overflow-auto">
                            {log.errorMessage ??
                              JSON.stringify(log.result, null, 2)}
                          </pre>
                        </div>
                      </div>
                    </TableCell>
                  </TableRow>
                )}
              </>
            );
          })}
        </TableBody>
      </Table>
    </div>
  );
}
