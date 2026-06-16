import type { ProjectDetail, KbVersion, KbVersionStatus } from "../lib/types";
import { useKbVersions, usePublishKbVersion } from "../lib/queries";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";

function statusBadge(status: KbVersionStatus) {
  switch (status) {
    case "draft":
      return <Badge variant="secondary">draft</Badge>;
    case "published":
      return <Badge variant="default">published</Badge>;
    case "archived":
      return <Badge variant="outline">archived</Badge>;
  }
}

function formatDate(iso: string | null): string {
  if (!iso) return "—";
  return new Date(iso).toLocaleString();
}

function VersionRow({
  projectId,
  version,
  isDefault,
}: {
  projectId: string;
  version: KbVersion;
  isDefault: boolean;
}) {
  const publish = usePublishKbVersion(projectId);
  const canPublish = version.status !== "archived" && !isDefault;
  const confirmMsg = isDefault
    ? null
    : version.status === "draft"
      ? `Publish "${version.label}" and make it the default version served by the MCP?`
      : `Set "${version.label}" as the default version served by the MCP?`;
  return (
    <TableRow>
      <TableCell className="align-top font-medium">
        <div className="flex items-center gap-2">
          {version.label}
          {isDefault && <Badge variant="secondary">default</Badge>}
        </div>
        {version.parentVersionId && (
          <div className="text-[11px] text-muted-foreground mt-0.5">
            forked from parent
          </div>
        )}
      </TableCell>
      <TableCell className="align-top">{statusBadge(version.status)}</TableCell>
      <TableCell className="align-top text-xs text-muted-foreground">
        {formatDate(version.createdAt)}
      </TableCell>
      <TableCell className="align-top text-xs text-muted-foreground">
        {formatDate(version.publishedAt)}
      </TableCell>
      <TableCell className="text-right align-top">
        {canPublish && (
          <Button
            size="sm"
            variant="outline"
            disabled={publish.isPending}
            onClick={() => {
              if (confirmMsg && !confirm(confirmMsg)) return;
              publish.mutate(version.id);
            }}
          >
            {publish.isPending
              ? "Publishing…"
              : version.status === "draft"
                ? "Publish"
                : "Make default"}
          </Button>
        )}
      </TableCell>
    </TableRow>
  );
}

export function ProjectVersionsPanel({ project }: { project: ProjectDetail }) {
  const { data, isLoading } = useKbVersions(project.id);
  const versions = data?.versions ?? [];
  const defaultId = data?.defaultVersionId ?? null;

  return (
    <Card>
      <CardHeader>
        <CardTitle className="text-base">Versions</CardTitle>
        <p className="text-xs text-muted-foreground mt-1">
          Each sync (upload, Confluence, Collibra, admin MCP writes) lands in
          this project's open <em>draft</em> — never touching what the MCP
          currently serves. Publish a version to promote it as the{" "}
          <em>default</em> returned by{" "}
          <code className="text-[11px]">search_context</code>. Clients can pin
          an older one with{" "}
          <code className="text-[11px]">?version=&lt;label&gt;</code> on the
          MCP URL.
        </p>
      </CardHeader>
      <CardContent className="space-y-4">
        {isLoading ? (
          <div className="text-xs text-muted-foreground">Loading…</div>
        ) : versions.length === 0 ? (
          <div className="rounded border border-dashed p-6 text-center text-sm text-muted-foreground">
            No versions yet. One will be created automatically on the first
            sync or admin MCP write.
          </div>
        ) : (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Version</TableHead>
                <TableHead>Status</TableHead>
                <TableHead>Created</TableHead>
                <TableHead>Published</TableHead>
                <TableHead className="text-right">Actions</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {versions.map((v) => (
                <VersionRow
                  key={v.id}
                  projectId={project.id}
                  version={v}
                  isDefault={v.id === defaultId}
                />
              ))}
            </TableBody>
          </Table>
        )}
      </CardContent>
    </Card>
  );
}
