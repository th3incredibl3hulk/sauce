import { createFileRoute } from "@tanstack/react-router";
import {
  useDocuments,
  useUploadDocuments,
  useDeleteDocument,
} from "../lib/queries";
import { useRef } from "react";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import {
  Table,
  TableHeader,
  TableBody,
  TableHead,
  TableRow,
  TableCell,
} from "@/components/ui/table";

export const Route = createFileRoute("/documents")({
  component: DocumentsPage,
});

function DocumentsPage() {
  const { data: docs, isLoading } = useDocuments();
  const upload = useUploadDocuments();
  const deleteMut = useDeleteDocument();
  const fileRef = useRef<HTMLInputElement>(null);

  function handleUpload() {
    const files = fileRef.current?.files;
    if (files && files.length > 0) {
      upload.mutate(files, {
        onSuccess: () => {
          if (fileRef.current) fileRef.current.value = "";
        },
      });
    }
  }

  return (
    <div>
      <div className="mb-6">
        <h2 className="text-2xl font-semibold tracking-tight">Documents</h2>
        <p className="text-sm text-muted-foreground">
          Upload and manage source documents for ontology generation.
        </p>
      </div>

      <Card className="mb-6">
        <CardContent>
          <div className="flex items-center gap-4">
            <input
              ref={fileRef}
              type="file"
              multiple
              accept=".md,.txt,.csv"
              className="block text-sm text-muted-foreground file:mr-4 file:py-2 file:px-4 file:rounded-lg file:border-0 file:bg-secondary file:text-secondary-foreground file:font-medium hover:file:bg-secondary/80 file:cursor-pointer"
            />
            <Button onClick={handleUpload} disabled={upload.isPending}>
              {upload.isPending ? "Uploading..." : "Upload"}
            </Button>
          </div>
        </CardContent>
      </Card>

      {isLoading ? (
        <p className="text-muted-foreground">Loading...</p>
      ) : !docs?.length ? (
        <div className="flex flex-col items-center justify-center rounded-lg border border-dashed p-12 text-center">
          <p className="text-muted-foreground">No documents uploaded yet.</p>
        </div>
      ) : (
        <Card className="overflow-hidden">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Name</TableHead>
                <TableHead>Size</TableHead>
                <TableHead>Uploaded</TableHead>
                <TableHead className="w-20" />
              </TableRow>
            </TableHeader>
            <TableBody>
              {docs.map((doc) => (
                <TableRow key={doc.id}>
                  <TableCell className="font-medium">
                    {doc.originalName}
                  </TableCell>
                  <TableCell className="text-muted-foreground">
                    {(doc.sizeBytes / 1024).toFixed(1)} KB
                  </TableCell>
                  <TableCell className="text-muted-foreground">
                    {new Date(doc.createdAt).toLocaleDateString()}
                  </TableCell>
                  <TableCell>
                    <Button
                      variant="destructive"
                      size="xs"
                      onClick={() => deleteMut.mutate(doc.id)}
                    >
                      Delete
                    </Button>
                  </TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
        </Card>
      )}
    </div>
  );
}
