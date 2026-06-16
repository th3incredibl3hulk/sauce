import { useMemo } from "react";
import type { SkillFileEntry } from "../lib/types";
import { cn } from "@/lib/utils";
import { FileText, Folder, FolderOpen, Trash2 } from "lucide-react";

type Node =
  | { kind: "file"; path: string; entry: SkillFileEntry }
  | { kind: "dir"; path: string; name: string; children: Node[] };

function buildTree(files: SkillFileEntry[]): Node[] {
  const root: Node[] = [];
  const dirIndex = new Map<string, Node & { kind: "dir" }>();

  const ensureDir = (dirPath: string): Node[] => {
    if (!dirPath) return root;
    const existing = dirIndex.get(dirPath);
    if (existing) return existing.children;
    const parentPath = dirPath.split("/").slice(0, -1).join("/");
    const name = dirPath.split("/").pop()!;
    const parentChildren = ensureDir(parentPath);
    const node: Node & { kind: "dir" } = {
      kind: "dir",
      path: dirPath,
      name,
      children: [],
    };
    parentChildren.push(node);
    dirIndex.set(dirPath, node);
    return node.children;
  };

  const sorted = [...files].sort((a, b) => a.path.localeCompare(b.path));
  for (const f of sorted) {
    const parts = f.path.split("/");
    const dirPath = parts.slice(0, -1).join("/");
    const bucket = ensureDir(dirPath);
    bucket.push({ kind: "file", path: f.path, entry: f });
  }

  const sortNodes = (nodes: Node[]): Node[] => {
    const dirs = nodes.filter((n): n is Node & { kind: "dir" } => n.kind === "dir");
    const files = nodes.filter((n) => n.kind === "file");
    dirs.forEach((d) => (d.children = sortNodes(d.children)));
    return [...dirs.sort((a, b) => a.name.localeCompare(b.name)), ...files];
  };
  return sortNodes(root);
}

export function SkillFileTree({
  files,
  selectedPath,
  onSelect,
  onDelete,
  canEdit,
}: {
  files: SkillFileEntry[];
  selectedPath: string | null;
  onSelect: (path: string) => void;
  onDelete?: (path: string) => void;
  canEdit: boolean;
}) {
  const tree = useMemo(() => buildTree(files), [files]);
  return (
    <ul className="text-sm">
      {tree.map((n) => (
        <TreeNode
          key={n.path}
          node={n}
          depth={0}
          selectedPath={selectedPath}
          onSelect={onSelect}
          onDelete={onDelete}
          canEdit={canEdit}
        />
      ))}
    </ul>
  );
}

function TreeNode({
  node,
  depth,
  selectedPath,
  onSelect,
  onDelete,
  canEdit,
}: {
  node: Node;
  depth: number;
  selectedPath: string | null;
  onSelect: (path: string) => void;
  onDelete?: (path: string) => void;
  canEdit: boolean;
}) {
  const indent = { paddingLeft: `${depth * 12 + 8}px` };
  if (node.kind === "dir") {
    return (
      <li>
        <div className="flex items-center gap-1 py-1 text-muted-foreground" style={indent}>
          <FolderOpen className="size-4" />
          <span>{node.name}</span>
        </div>
        <ul>
          {node.children.map((c) => (
            <TreeNode
              key={c.path}
              node={c}
              depth={depth + 1}
              selectedPath={selectedPath}
              onSelect={onSelect}
              onDelete={onDelete}
              canEdit={canEdit}
            />
          ))}
        </ul>
      </li>
    );
  }
  const isSelected = node.path === selectedPath;
  const name = node.path.split("/").pop()!;
  return (
    <li>
      <div
        className={cn(
          "group flex items-center gap-1 rounded py-1 pr-2 hover:bg-accent cursor-pointer",
          isSelected && "bg-accent"
        )}
        style={indent}
        onClick={() => onSelect(node.path)}
      >
        <FileText className="size-4 text-muted-foreground" />
        <span className="flex-1 truncate">{name}</span>
        {canEdit && onDelete && (
          <button
            type="button"
            className="invisible group-hover:visible text-muted-foreground hover:text-destructive"
            onClick={(e) => {
              e.stopPropagation();
              if (confirm(`Delete ${node.path}?`)) onDelete(node.path);
            }}
          >
            <Trash2 className="size-3.5" />
          </button>
        )}
      </div>
    </li>
  );
}
