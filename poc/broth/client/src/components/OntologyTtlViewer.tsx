import { Button } from "@/components/ui/button";

export function OntologyTtlViewer({ ttl }: { ttl: string }) {
  function handleDownload() {
    const blob = new Blob([ttl], { type: "text/turtle" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = "ontology.ttl";
    a.click();
    URL.revokeObjectURL(url);
  }

  return (
    <div className="p-4">
      <div className="flex justify-end mb-2">
        <Button variant="link" size="sm" onClick={handleDownload}>
          Download .ttl
        </Button>
      </div>
      <pre className="rounded-lg bg-foreground/[0.03] p-4 text-sm overflow-auto max-h-[600px] whitespace-pre-wrap border">
        {ttl}
      </pre>
    </div>
  );
}
