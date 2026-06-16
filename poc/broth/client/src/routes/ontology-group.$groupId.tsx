import { createFileRoute, useNavigate, redirect } from "@tanstack/react-router";
import {
  useOntologyGroup,
  useDocuments,
  useCancelOntology,
  useRelaunchOntology,
  useDeleteOntologyGroup,
} from "../lib/queries";
import { OntologyGraph } from "../components/OntologyGraph";
import { OntologyTtlViewer } from "../components/OntologyTtlViewer";
import { OntologyTreeView } from "../components/OntologyTreeView";
import { OntologyChatPanel } from "../components/OntologyChatPanel";
import { OntologyChangeHistory } from "../components/OntologyChangeHistory";
import { SourceDocumentSheet } from "../components/SourceDocumentSheet";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { Tabs, TabsList, TabsTrigger, TabsContent } from "@/components/ui/tabs";
import { Alert, AlertTitle, AlertDescription } from "@/components/ui/alert";
import {
  DropdownMenu,
  DropdownMenuTrigger,
  DropdownMenuContent,
  DropdownMenuItem,
} from "@/components/ui/dropdown-menu";
import { MoreHorizontalIcon } from "lucide-react";
import {
  Table,
  TableHeader,
  TableBody,
  TableHead,
  TableRow,
  TableCell,
} from "@/components/ui/table";
import { useState } from "react";
import type { Ontology, PendingProposal } from "../lib/types";

declare const __ONTOLOGIES_FF__: boolean;

export const Route = createFileRoute("/ontology-group/$groupId")({
  beforeLoad: () => {
    if (!__ONTOLOGIES_FF__) throw redirect({ to: "/projects" });
  },
  component: OntologyPage,
});

interface RunContentProps {
  run: Ontology;
  groupId: string;
  panelState: PanelState;
  setPanelState: (s: PanelState) => void;
  onSourceClick: (documentId: string, highlight?: string) => void;
}

function RunContent({
  run,
  groupId,
  panelState,
  setPanelState,
  onSourceClick,
}: RunContentProps) {
  const [pendingProposal, setPendingProposal] = useState<PendingProposal | null>(null);
  const cancelMut = useCancelOntology(groupId);
  const relaunchMut = useRelaunchOntology(groupId);

  if (run.status === "pending" || run.status === "generating") {
    const pct = Math.max(0, Math.min(100, run.progress ?? 0));
    const stage = run.progressStage ?? (run.status === "pending" ? "waiting" : "starting");
    const cancelling = run.cancelRequested || cancelMut.isPending;
    return (
      <Card>
        <CardContent className="flex flex-col gap-3 py-6">
          <div className="flex items-center justify-between gap-3">
            <div className="flex items-center gap-3 min-w-0">
              <div className="animate-spin h-4 w-4 border-2 border-primary border-t-transparent rounded-full shrink-0" />
              <span className="text-sm text-muted-foreground truncate">
                {cancelling ? "Cancelling…" : stage}
              </span>
            </div>
            <div className="flex items-center gap-2">
              <span className="text-xs tabular-nums text-muted-foreground">
                {pct}%
              </span>
              <Button
                size="sm"
                variant="outline"
                disabled={cancelling}
                onClick={() => cancelMut.mutate(run.id)}
              >
                Cancel
              </Button>
            </div>
          </div>
          <div className="h-2 rounded-full bg-muted overflow-hidden">
            <div
              className="h-full bg-primary transition-all"
              style={{ width: `${pct}%` }}
            />
          </div>
        </CardContent>
      </Card>
    );
  }

  if (run.status === "failed") {
    return (
      <div className="space-y-3">
        <Alert variant="destructive">
          <AlertTitle>Generation failed</AlertTitle>
          <AlertDescription>{run.errorMessage}</AlertDescription>
        </Alert>
        <Button
          size="sm"
          onClick={() => relaunchMut.mutate(run.id)}
          disabled={relaunchMut.isPending}
        >
          {relaunchMut.isPending ? "Relaunching…" : "Relaunch"}
        </Button>
      </div>
    );
  }

  if (run.status === "cancelled") {
    return (
      <div className="space-y-3">
        <Alert>
          <AlertTitle>Cancelled</AlertTitle>
          <AlertDescription>
            This generation was cancelled before it finished.
          </AlertDescription>
        </Alert>
        <Button
          size="sm"
          onClick={() => relaunchMut.mutate(run.id)}
          disabled={relaunchMut.isPending}
        >
          {relaunchMut.isPending ? "Relaunching…" : "Relaunch"}
        </Button>
      </div>
    );
  }

  const panelOpen = panelState.ontologyId === run.id;
  const previewTtl =
    panelOpen && pendingProposal?.previewTtl ? pendingProposal.previewTtl : null;

  return (
    <div className="flex gap-4">
      <div className="flex-1 min-w-0">
        <Tabs defaultValue="graph">
          <div className="flex items-center justify-between gap-2">
            <TabsList>
              <TabsTrigger value="graph">Graph</TabsTrigger>
              <TabsTrigger value="tree">Tree</TabsTrigger>
              <TabsTrigger value="ttl">TTL Source</TabsTrigger>
            </TabsList>
            {!panelOpen && (
              <Button
                size="sm"
                variant="outline"
                onClick={() =>
                  setPanelState({ ontologyId: run.id, readOnly: false })
                }
              >
                Edit with chat
              </Button>
            )}
          </div>
          <TabsContent value="graph">
            <Card>
              <CardContent className="p-0">
                <OntologyGraph
                  ttl={run.ttlContent!}
                  previewTtl={previewTtl}
                  ontologyId={run.id}
                  onSourceClick={onSourceClick}
                />
              </CardContent>
            </Card>
          </TabsContent>
          <TabsContent value="tree">
            <Card>
              <CardContent className="p-0">
                <OntologyTreeView
                  ttl={previewTtl ?? run.ttlContent!}
                  ontologyId={run.id}
                  onSourceClick={onSourceClick}
                />
              </CardContent>
            </Card>
          </TabsContent>
          <TabsContent value="ttl">
            <Card>
              <CardContent className="p-0">
                <OntologyTtlViewer ttl={previewTtl ?? run.ttlContent!} />
              </CardContent>
            </Card>
          </TabsContent>
        </Tabs>
      </div>
      {panelOpen && (
        <div className="w-[420px] shrink-0 h-[700px]">
          <OntologyChatPanel
            ontologyId={run.id}
            groupId={groupId}
            onClose={() => {
              setPendingProposal(null);
              setPanelState({ ontologyId: null });
            }}
            onProposalChange={setPendingProposal}
            readOnly={panelState.readOnly}
            existingConversationId={panelState.existingConversationId}
          />
        </div>
      )}
    </div>
  );
}

interface PanelState {
  ontologyId: string | null;
  readOnly?: boolean;
  existingConversationId?: string;
}

function OntologyPage() {
  const { groupId } = Route.useParams();
  const navigate = useNavigate();
  const deleteMut = useDeleteOntologyGroup();
  const { data: runs, isLoading } = useOntologyGroup(groupId);
  const { data: allDocs } = useDocuments();
  const [panelState, setPanelState] = useState<PanelState>({ ontologyId: null });
  const [openDoc, setOpenDoc] = useState<{
    id: string;
    highlight?: string;
  } | null>(null);

  if (isLoading) return <p className="text-muted-foreground">Loading...</p>;
  if (!runs?.length) return <p className="text-destructive">Not found.</p>;

  // Legacy groups may have more than one run (direct/ner/hybrid). Pick the most
  // advanced one: completed > generating > pending > failed > cancelled.
  const rank: Record<string, number> = {
    completed: 4,
    generating: 3,
    pending: 2,
    failed: 1,
    cancelled: 0,
  };
  const run = [...runs].sort(
    (a, b) => (rank[b.status] ?? -1) - (rank[a.status] ?? -1)
  )[0];

  const name = run.name;
  const useCase = run.useCase;
  const documentIds = run.documentIds ?? [];
  const collibraSources = run.collibraSources ?? [];
  const sourceDocs = allDocs?.filter((d) => documentIds.includes(d.id)) ?? [];
  const fileDocs = sourceDocs.filter((d) => d.sourceId !== "collibra");
  const collibraDocs = sourceDocs.filter((d) => d.sourceId === "collibra");

  return (
    <div>
      <div className="mb-6 flex items-start justify-between gap-4">
        <div className="min-w-0">
          <h2 className="text-2xl font-semibold tracking-tight">{name}</h2>
          <p className="text-sm text-muted-foreground mt-1">{useCase}</p>
        </div>
        <DropdownMenu>
          <DropdownMenuTrigger
            render={
              <Button
                variant="ghost"
                size="icon-sm"
                aria-label="Open menu"
                disabled={deleteMut.isPending}
              />
            }
          >
            <MoreHorizontalIcon className="h-4 w-4" />
          </DropdownMenuTrigger>
          <DropdownMenuContent>
            <DropdownMenuItem
              variant="destructive"
              onClick={() => {
                if (!confirm(`Delete "${name}"? This cannot be undone.`)) return;
                deleteMut.mutate(groupId, {
                  onSuccess: () => navigate({ to: "/ontologies" }),
                });
              }}
            >
              Delete
            </DropdownMenuItem>
          </DropdownMenuContent>
        </DropdownMenu>
      </div>

      <RunContent
        run={run}
        groupId={groupId}
        panelState={panelState}
        setPanelState={setPanelState}
        onSourceClick={(id, highlight) => setOpenDoc({ id, highlight })}
      />

      {run.status === "completed" && (
        <OntologyChangeHistory
          ontologyId={run.id}
          onOpenConversation={(conversationId) => {
            setPanelState({
              ontologyId: run.id,
              readOnly: true,
              existingConversationId: conversationId,
            });
          }}
        />
      )}

      <section className="mt-8">
        <h3 className="text-lg font-semibold tracking-tight mb-3">
          Source documents{" "}
          <span className="text-muted-foreground font-normal">
            ({documentIds.length})
          </span>
        </h3>
        {documentIds.length === 0 && collibraSources.length === 0 ? (
          <p className="text-sm text-muted-foreground">
            No source documents linked.
          </p>
        ) : (
          <Tabs defaultValue={fileDocs.length > 0 ? "files" : "collibra"}>
            <TabsList>
              <TabsTrigger value="files">
                Files ({fileDocs.length})
              </TabsTrigger>
              <TabsTrigger value="collibra">
                Collibra ({collibraSources.length})
              </TabsTrigger>
            </TabsList>

            <TabsContent value="files" className="mt-3">
              {fileDocs.length === 0 ? (
                <p className="text-sm text-muted-foreground">
                  No file documents linked.
                </p>
              ) : (
                <Card className="overflow-hidden">
                  <Table>
                    <TableHeader>
                      <TableRow>
                        <TableHead>Name</TableHead>
                        <TableHead>Size</TableHead>
                        <TableHead>Uploaded</TableHead>
                      </TableRow>
                    </TableHeader>
                    <TableBody>
                      {fileDocs.map((doc) => (
                        <TableRow
                          key={doc.id}
                          onClick={() => setOpenDoc({ id: doc.id })}
                          className="cursor-pointer"
                        >
                          <TableCell className="font-medium">
                            {doc.originalName}
                          </TableCell>
                          <TableCell className="text-muted-foreground">
                            {(doc.sizeBytes / 1024).toFixed(1)} KB
                          </TableCell>
                          <TableCell className="text-muted-foreground">
                            {new Date(doc.createdAt).toLocaleDateString()}
                          </TableCell>
                        </TableRow>
                      ))}
                    </TableBody>
                  </Table>
                </Card>
              )}
            </TabsContent>

            <TabsContent value="collibra" className="mt-3">
              {collibraSources.length === 0 ? (
                <p className="text-sm text-muted-foreground">
                  No Collibra glossaries linked.
                </p>
              ) : (
                <div className="space-y-4">
                  {collibraSources.map((source) => {
                    const imported = collibraDocs.filter(
                      (d) =>
                        d.sourceDocumentId != null &&
                        source.assetIds.includes(d.sourceDocumentId)
                    );
                    return (
                      <Card key={source.glossaryId} className="overflow-hidden">
                        <div className="flex items-center justify-between gap-2 border-b bg-muted/30 px-4 py-2 text-sm">
                          <span className="font-medium">
                            {source.glossaryName}
                          </span>
                          <span className="text-xs text-muted-foreground">
                            {imported.length} imported
                            {source.assetIds.length > imported.length
                              ? ` / ${source.assetIds.length} selected`
                              : ""}
                          </span>
                        </div>
                        {imported.length === 0 ? (
                          <p className="px-4 py-3 text-sm text-muted-foreground">
                            No documents imported yet.
                          </p>
                        ) : (
                          <Table>
                            <TableHeader>
                              <TableRow>
                                <TableHead>Name</TableHead>
                                <TableHead>Size</TableHead>
                                <TableHead>Imported</TableHead>
                              </TableRow>
                            </TableHeader>
                            <TableBody>
                              {imported.map((doc) => (
                                <TableRow
                                  key={doc.id}
                                  onClick={() => setOpenDoc({ id: doc.id })}
                                  className="cursor-pointer"
                                >
                                  <TableCell className="font-medium">
                                    {doc.originalName}
                                  </TableCell>
                                  <TableCell className="text-muted-foreground">
                                    {(doc.sizeBytes / 1024).toFixed(1)} KB
                                  </TableCell>
                                  <TableCell className="text-muted-foreground">
                                    {new Date(doc.createdAt).toLocaleDateString()}
                                  </TableCell>
                                </TableRow>
                              ))}
                            </TableBody>
                          </Table>
                        )}
                      </Card>
                    );
                  })}
                </div>
              )}
            </TabsContent>
          </Tabs>
        )}
      </section>

      <SourceDocumentSheet
        documentId={openDoc?.id ?? null}
        highlight={openDoc?.highlight}
        onClose={() => setOpenDoc(null)}
      />
    </div>
  );
}
