import { useEffect, useMemo, useRef, useState } from "react";
import type { DragEvent, ChangeEvent } from "react";
import type { ProjectDetail, ProjectKbItem } from "../lib/types";
import {
  useUploadKbFiles,
  useDeleteKbItem,
  useDeleteKbFolder,
  useDocument,
  useWarnings,
  useIntegrationCredentials,
} from "../lib/queries";
import type { ProjectWarning } from "../lib/types";
import { WarningCard, WarningCountBadge } from "./warnings-ui";

declare const __WARNINGS_FF__: boolean;
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Badge } from "@/components/ui/badge";
import {
  ChevronDownIcon,
  ChevronRightIcon,
  FileTextIcon,
  FolderIcon,
  FolderPlusIcon,
  FolderOpenIcon,
  PlusIcon,
  TrashIcon,
  UploadIcon,
} from "lucide-react";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { ConfluenceImportDialog } from "./ConfluenceImportDialog";
import { CollibraImportDialog } from "./CollibraImportDialog";
import { ProjectSourcesList, SourceSyncStatus } from "./ProjectSourcesList";

const ACCEPTED_EXTS = [".md", ".txt", ".csv"];
const hasAcceptedExt = (name: string) =>
  ACCEPTED_EXTS.some((ext) => name.toLowerCase().endsWith(ext));

interface DroppedFile {
  file: File;
  folderPath: string | null;
}

async function readAllEntries(
  reader: FileSystemDirectoryReader
): Promise<FileSystemEntry[]> {
  const all: FileSystemEntry[] = [];
  while (true) {
    const batch = await new Promise<FileSystemEntry[]>((resolve, reject) => {
      reader.readEntries(resolve, reject);
    });
    if (batch.length === 0) break;
    all.push(...batch);
  }
  return all;
}

async function filesFromEntry(
  entry: FileSystemEntry,
  prefix: string
): Promise<DroppedFile[]> {
  if (entry.name.startsWith(".")) return [];
  if (entry.isFile) {
    const fe = entry as FileSystemFileEntry;
    if (!hasAcceptedExt(fe.name)) return [];
    const file = await new Promise<File>((r, j) => fe.file(r, j));
    return [{ file, folderPath: prefix || null }];
  }
  if (entry.isDirectory) {
    const de = entry as FileSystemDirectoryEntry;
    const children = await readAllEntries(de.createReader());
    const nextPrefix = prefix ? `${prefix}/${de.name}` : de.name;
    const nested = await Promise.all(
      children.map((c) => filesFromEntry(c, nextPrefix))
    );
    return nested.flat();
  }
  return [];
}

async function collectDrop(
  dt: DataTransfer,
  basePath: string | null
): Promise<DroppedFile[]> {
  const items = dt.items ? Array.from(dt.items) : [];
  if (items.length > 0 && typeof items[0].webkitGetAsEntry === "function") {
    const entries = items
      .map((it) => it.webkitGetAsEntry())
      .filter((e): e is FileSystemEntry => !!e);
    const nested = await Promise.all(
      entries.map((e) => filesFromEntry(e, basePath ?? ""))
    );
    return nested.flat();
  }
  return Array.from(dt.files)
    .filter((f) => hasAcceptedExt(f.name))
    .map((file) => ({ file, folderPath: basePath }));
}

function dirnameOf(relativePath: string): string | null {
  const i = relativePath.lastIndexOf("/");
  if (i <= 0) return null;
  return relativePath.slice(0, i);
}

function collectFromFolderInput(
  files: FileList,
  basePath: string | null
): DroppedFile[] {
  const result: DroppedFile[] = [];
  for (const file of Array.from(files)) {
    if (!hasAcceptedExt(file.name)) continue;
    const rel = (file as File & { webkitRelativePath?: string })
      .webkitRelativePath;
    const dir = rel ? dirnameOf(rel) : null;
    const full = [basePath, dir].filter(Boolean).join("/") || null;
    result.push({ file, folderPath: full });
  }
  return result;
}

// ----- Tree model -----

interface TreeFolder {
  name: string;
  path: string; // full path from root
  children: Map<string, TreeFolder>;
  items: ProjectKbItem[];
}

// Collect all warnings from a folder's descendant items (not folders — only
// items have warnings). Used to render an aggregated count badge on folder
// rows.
function collectFolderWarnings(
  folder: TreeFolder,
  warningsByDocId: Map<string, ProjectWarning[]>
): ProjectWarning[] {
  const out: ProjectWarning[] = [];
  for (const item of folder.items) {
    const list = warningsByDocId.get(item.documentId);
    if (list) out.push(...list);
  }
  for (const child of folder.children.values()) {
    out.push(...collectFolderWarnings(child, warningsByDocId));
  }
  return out;
}

function buildTree(
  kbItems: ProjectKbItem[],
  virtualFolders: string[]
): TreeFolder {
  const root: TreeFolder = {
    name: "",
    path: "",
    children: new Map(),
    items: [],
  };

  const ensureFolder = (path: string): TreeFolder => {
    if (!path) return root;
    const parts = path.split("/").filter(Boolean);
    let node = root;
    let acc = "";
    for (const part of parts) {
      acc = acc ? `${acc}/${part}` : part;
      let child = node.children.get(part);
      if (!child) {
        child = { name: part, path: acc, children: new Map(), items: [] };
        node.children.set(part, child);
      }
      node = child;
    }
    return node;
  };

  for (const path of virtualFolders) ensureFolder(path);
  for (const item of kbItems) {
    const folder = ensureFolder(item.folderPath ?? "");
    folder.items.push(item);
  }
  return root;
}

// ----- Components -----

function SourceBadge({ origin }: { origin: ProjectKbItem["origin"] }) {
  const label =
    origin === "confluence_page"
      ? "Confluence"
      : origin === "collibra_glossary"
        ? "Collibra glossary"
        : origin === "collibra_data_product"
          ? "Collibra data product"
          : "File upload";
  return (
    <Badge variant="secondary" className="text-[10px] font-normal">
      {label}
    </Badge>
  );
}

interface AddMenusProps {
  target: string; // folder path ("" = root) where new items should land
  onUploadFiles?: (target: string) => void;
  onUploadFolder?: (target: string) => void;
  onNewFolder?: (target: string) => void;
  compact?: boolean;
}

function AddMenus({
  target,
  onUploadFiles,
  onUploadFolder,
  onNewFolder,
  compact = false,
}: AddMenusProps) {
  const triggerProps = compact
    ? { size: "icon-sm" as const, variant: "ghost" as const }
    : { size: "sm" as const, variant: "ghost" as const };
  const showUpload = onUploadFiles || onUploadFolder;
  const showNew = !!onNewFolder;
  return (
    <div className="flex items-center gap-0.5" onClick={(e) => e.stopPropagation()}>
      {showUpload && (
        <DropdownMenu>
          <DropdownMenuTrigger
            render={<Button {...triggerProps} title="Upload" />}
          >
            <UploadIcon className="h-3.5 w-3.5" />
            {!compact && <span className="ml-1">Upload</span>}
          </DropdownMenuTrigger>
          <DropdownMenuContent align="start">
            {onUploadFiles && (
              <DropdownMenuItem onClick={() => onUploadFiles(target)}>
                <FileTextIcon className="h-4 w-4 mr-2" />
                Files…
              </DropdownMenuItem>
            )}
            {onUploadFolder && (
              <DropdownMenuItem onClick={() => onUploadFolder(target)}>
                <FolderOpenIcon className="h-4 w-4 mr-2" />
                Folder…
              </DropdownMenuItem>
            )}
          </DropdownMenuContent>
        </DropdownMenu>
      )}
      {showNew && (
        <DropdownMenu>
          <DropdownMenuTrigger
            render={<Button {...triggerProps} title="Create new" />}
          >
            <PlusIcon className="h-3.5 w-3.5" />
            {!compact && <span className="ml-1">New</span>}
          </DropdownMenuTrigger>
          <DropdownMenuContent align="start">
            {onNewFolder && (
              <DropdownMenuItem onClick={() => onNewFolder(target)}>
                <FolderPlusIcon className="h-4 w-4 mr-2" />
                New folder
              </DropdownMenuItem>
            )}
          </DropdownMenuContent>
        </DropdownMenu>
      )}
    </div>
  );
}

interface TreeProps {
  folder: TreeFolder;
  depth: number;
  expanded: Set<string>;
  toggle: (path: string) => void;
  selected: string | null;
  onSelectItem: (item: ProjectKbItem) => void;
  selectedFolder: string;
  onSelectFolder: (path: string) => void;
  onDropInto: (path: string, files: DroppedFile[]) => Promise<void>;
  addMenuProps: Omit<AddMenusProps, "target" | "compact">;
  newFolderAt: string | null;
  renderNewFolderInput: () => React.ReactNode;
  onDeleteItem: (item: ProjectKbItem) => void;
  onDeleteFolder: (folder: TreeFolder) => void;
  warningsByDocId: Map<string, ProjectWarning[]>;
}

function TreeNode(props: TreeProps) {
  const {
    folder,
    depth,
    expanded,
    toggle,
    selected,
    onSelectItem,
    selectedFolder,
    onSelectFolder,
    onDropInto,
    addMenuProps,
    newFolderAt,
    renderNewFolderInput,
    onDeleteItem,
    onDeleteFolder,
    warningsByDocId,
  } = props;
  const isOpen = depth === 0 || expanded.has(folder.path);
  const [dragOver, setDragOver] = useState(false);

  async function handleDrop(e: DragEvent<HTMLDivElement>) {
    e.preventDefault();
    e.stopPropagation();
    setDragOver(false);
    const dropped = await collectDrop(e.dataTransfer, folder.path || null);
    if (dropped.length > 0) await onDropInto(folder.path, dropped);
  }

  const sortedChildren = Array.from(folder.children.values()).sort((a, b) =>
    a.name.localeCompare(b.name)
  );
  const sortedItems = [...folder.items].sort((a, b) =>
    a.originalName.localeCompare(b.originalName)
  );

  const childIndent = (depth + 1) * 12 + 4;

  return (
    <div>
      {depth > 0 && (
        <div
          onDragOver={(e) => {
            e.preventDefault();
            e.stopPropagation();
            setDragOver(true);
          }}
          onDragLeave={(e) => {
            e.preventDefault();
            setDragOver(false);
          }}
          onDrop={handleDrop}
          onClick={() => {
            toggle(folder.path);
            onSelectFolder(folder.path);
          }}
          className={`group flex items-center gap-1 px-2 py-1 text-sm rounded cursor-pointer hover:bg-accent/60 ${
            selectedFolder === folder.path ? "bg-accent" : ""
          } ${dragOver ? "ring-2 ring-primary" : ""}`}
          style={{ paddingLeft: `${depth * 12 + 4}px` }}
        >
          {isOpen ? (
            <ChevronDownIcon className="h-3.5 w-3.5 text-muted-foreground" />
          ) : (
            <ChevronRightIcon className="h-3.5 w-3.5 text-muted-foreground" />
          )}
          {isOpen ? (
            <FolderOpenIcon className="h-4 w-4 text-muted-foreground" />
          ) : (
            <FolderIcon className="h-4 w-4 text-muted-foreground" />
          )}
          <span className="truncate flex-1">{folder.name}</span>
          {(() => {
            const fw = collectFolderWarnings(folder, warningsByDocId);
            return fw.length > 0 ? <WarningCountBadge warnings={fw} /> : null;
          })()}
          <div className="opacity-0 group-hover:opacity-100 transition-opacity flex items-center">
            <AddMenus target={folder.path} compact {...addMenuProps} />
            <Button
              size="icon-sm"
              variant="ghost"
              title="Delete folder"
              onClick={(e) => {
                e.stopPropagation();
                onDeleteFolder(folder);
              }}
            >
              <TrashIcon className="h-3.5 w-3.5" />
            </Button>
          </div>
        </div>
      )}
      {isOpen && (
        <div>
          {newFolderAt === folder.path && (
            <div className="px-2 py-1" style={{ paddingLeft: `${childIndent}px` }}>
              {renderNewFolderInput()}
            </div>
          )}
          {sortedChildren.map((child) => (
            <TreeNode
              key={child.path}
              {...props}
              folder={child}
              depth={depth + 1}
            />
          ))}
          {sortedItems.map((item) => (
            <div
              key={item.itemId}
              onClick={() => onSelectItem(item)}
              className={`group flex items-center gap-2 px-2 py-1 text-sm rounded cursor-pointer hover:bg-accent/60 ${
                selected === item.itemId ? "bg-accent" : ""
              }`}
              style={{ paddingLeft: `${childIndent}px` }}
            >
              <FileTextIcon className="h-3.5 w-3.5 text-muted-foreground shrink-0" />
              <span className="truncate flex-1">{item.originalName}</span>
              {warningsByDocId.get(item.documentId) &&
                warningsByDocId.get(item.documentId)!.length > 0 && (
                  <WarningCountBadge
                    warnings={warningsByDocId.get(item.documentId)!}
                  />
                )}
              <Button
                size="icon-sm"
                variant="ghost"
                className="opacity-0 group-hover:opacity-100 transition-opacity"
                title="Delete"
                onClick={(e) => {
                  e.stopPropagation();
                  onDeleteItem(item);
                }}
              >
                <TrashIcon className="h-3.5 w-3.5" />
              </Button>
            </div>
          ))}
        </div>
      )}
    </div>
  );
}

interface ConfluenceHierarchyNode {
  item: ProjectKbItem;
  pageId: string;
  children: ConfluenceHierarchyNode[];
}

function buildConfluenceHierarchy(
  rootItem: ProjectKbItem,
  allConfluenceItems: ProjectKbItem[]
): ConfluenceHierarchyNode | null {
  const rootPageId = rootItem.metadata?.confluencePageId;
  if (!rootPageId) return null;

  const byPageId = new Map<string, ProjectKbItem>();
  for (const it of allConfluenceItems) {
    const pid = it.metadata?.confluencePageId;
    if (pid) byPageId.set(pid, it);
  }

  const childrenByParent = new Map<string, ProjectKbItem[]>();
  for (const it of allConfluenceItems) {
    const parent = it.metadata?.confluenceParentPageId;
    if (!parent) continue;
    const list = childrenByParent.get(parent) ?? [];
    list.push(it);
    childrenByParent.set(parent, list);
  }

  function walk(pageId: string): ConfluenceHierarchyNode | null {
    const item = byPageId.get(pageId);
    if (!item) return null;
    const kids = (childrenByParent.get(pageId) ?? [])
      .sort((a, b) => a.originalName.localeCompare(b.originalName))
      .map((c) => walk(c.metadata!.confluencePageId!))
      .filter((n): n is ConfluenceHierarchyNode => !!n);
    return { item, pageId, children: kids };
  }

  return walk(rootPageId);
}

function ConfluenceHierarchyTree({
  node,
  depth,
  expanded,
  onToggle,
  selectedItemId,
  onSelect,
  warningsByDocId,
}: {
  node: ConfluenceHierarchyNode;
  depth: number;
  expanded: Set<string>;
  onToggle: (pageId: string) => void;
  selectedItemId: string | null;
  onSelect: (item: ProjectKbItem) => void;
  warningsByDocId: Map<string, ProjectWarning[]>;
}) {
  const hasChildren = node.children.length > 0;
  const isOpen = expanded.has(node.pageId);
  const isSelected = selectedItemId === node.item.itemId;
  const warnings = warningsByDocId.get(node.item.documentId) ?? [];

  return (
    <div>
      <div
        className={`flex cursor-pointer items-center gap-1 rounded px-1 py-0.5 text-sm ${
          isSelected ? "bg-accent" : "hover:bg-muted/50"
        }`}
        style={{ paddingLeft: depth * 12 + 4 }}
        onClick={() => onSelect(node.item)}
      >
        {hasChildren ? (
          <button
            type="button"
            onClick={(e) => {
              e.stopPropagation();
              onToggle(node.pageId);
            }}
            className="flex h-4 w-4 shrink-0 items-center justify-center text-muted-foreground"
          >
            {isOpen ? (
              <ChevronDownIcon className="h-3.5 w-3.5" />
            ) : (
              <ChevronRightIcon className="h-3.5 w-3.5" />
            )}
          </button>
        ) : (
          <span className="inline-block w-4" />
        )}
        <FileTextIcon className="h-3.5 w-3.5 shrink-0 text-muted-foreground" />
        <span className="truncate">
          {node.item.originalName.replace(/\.md$/, "")}
        </span>
        {warnings.length > 0 && (
          <span className="ml-auto">
            <WarningCountBadge warnings={warnings} />
          </span>
        )}
      </div>
      {hasChildren && isOpen && (
        <div>
          {node.children.map((c) => (
            <ConfluenceHierarchyTree
              key={c.pageId}
              node={c}
              depth={depth + 1}
              expanded={expanded}
              onToggle={onToggle}
              selectedItemId={selectedItemId}
              onSelect={onSelect}
              warningsByDocId={warningsByDocId}
            />
          ))}
        </div>
      )}
    </div>
  );
}

function ConfluenceRootPane({
  rootItem,
  allConfluenceItems,
  projectId,
  onDelete,
  warningsByDocId,
}: {
  rootItem: ProjectKbItem;
  allConfluenceItems: ProjectKbItem[];
  projectId: string;
  onDelete: (item: ProjectKbItem) => void;
  warningsByDocId: Map<string, ProjectWarning[]>;
}) {
  const tree = useMemo(
    () => buildConfluenceHierarchy(rootItem, allConfluenceItems),
    [rootItem, allConfluenceItems]
  );
  const [selectedItemId, setSelectedItemId] = useState<string>(rootItem.itemId);
  const [expanded, setExpanded] = useState<Set<string>>(() => {
    const rootPageId = rootItem.metadata?.confluencePageId;
    return rootPageId ? new Set([rootPageId]) : new Set();
  });

  useEffect(() => {
    setSelectedItemId(rootItem.itemId);
    const rootPageId = rootItem.metadata?.confluencePageId;
    setExpanded(rootPageId ? new Set([rootPageId]) : new Set());
  }, [rootItem.itemId, rootItem.metadata?.confluencePageId]);

  const hasChildren = (tree?.children.length ?? 0) > 0;

  if (!tree || !hasChildren) {
    // Single-page selection: plain viewer.
    return (
      <Viewer
        key={rootItem.itemId}
        item={rootItem}
        projectId={projectId}
        onDelete={onDelete}
        warnings={warningsByDocId.get(rootItem.documentId) ?? []}
      />
    );
  }

  const selectedItem =
    allConfluenceItems.find((i) => i.itemId === selectedItemId) ?? rootItem;
  const selectedWarnings = warningsByDocId.get(selectedItem.documentId) ?? [];

  function toggle(pageId: string) {
    setExpanded((prev) => {
      const next = new Set(prev);
      if (next.has(pageId)) next.delete(pageId);
      else next.add(pageId);
      return next;
    });
  }

  return (
    <div className="flex h-full">
      <div className="w-64 shrink-0 overflow-auto border-r p-2">
        <div className="px-1 py-1 mb-1 text-[10px] uppercase tracking-wide text-muted-foreground border-b">
          Hierarchy
        </div>
        <ConfluenceHierarchyTree
          node={tree}
          depth={0}
          expanded={expanded}
          onToggle={toggle}
          selectedItemId={selectedItemId}
          onSelect={(item) => setSelectedItemId(item.itemId)}
          warningsByDocId={warningsByDocId}
        />
      </div>
      <div className="flex-1 min-w-0 overflow-hidden">
        <Viewer
          key={selectedItem.itemId}
          item={selectedItem}
          projectId={projectId}
          onDelete={onDelete}
          warnings={selectedWarnings}
        />
      </div>
    </div>
  );
}

function Viewer({
  item,
  projectId,
  onDelete,
  warnings,
}: {
  item: ProjectKbItem;
  projectId: string;
  onDelete: (item: ProjectKbItem) => void;
  warnings: ProjectWarning[];
}) {
  const { data: doc, isLoading } = useDocument(item.documentId);

  return (
    <div className="flex flex-col h-full">
      <div className="flex items-start justify-between gap-3 border-b px-4 py-3">
        <div className="min-w-0">
          <div className="flex items-center gap-2 mb-1">
            <SourceBadge origin={item.origin} />
            {item.folderPath && (
              <span className="text-xs text-muted-foreground truncate">
                {item.folderPath}
              </span>
            )}
          </div>
          <div className="font-medium truncate">{item.originalName}</div>
        </div>
        <div className="flex items-center gap-1 shrink-0">
          <Button
            size="sm"
            variant="ghost"
            onClick={() => onDelete(item)}
            title="Delete"
          >
            <TrashIcon className="h-4 w-4" />
          </Button>
        </div>
      </div>
      <div className="flex-1 overflow-hidden flex">
        <div className="flex-1 overflow-auto">
          {isLoading ? (
            <div className="p-4 text-sm text-muted-foreground">Loading…</div>
          ) : (
            <pre className="whitespace-pre-wrap break-words p-4 text-sm font-mono">
              {doc?.content ?? ""}
            </pre>
          )}
        </div>
        {__WARNINGS_FF__ && (
          <div className="w-72 shrink-0 border-l overflow-auto p-3 bg-muted/30">
            <div className="mb-2 text-[10px] uppercase tracking-wide text-muted-foreground">
              Warnings ({warnings.length})
            </div>
            {warnings.length === 0 ? (
              <div className="text-xs text-muted-foreground italic">
                No warnings on this source.
              </div>
            ) : (
              <div className="space-y-2">
                {warnings.map((w) => (
                  <WarningCard
                    key={w.id}
                    projectId={projectId}
                    warning={w}
                    showTargetTypeBadge={false}
                  />
                ))}
              </div>
            )}
          </div>
        )}
      </div>
    </div>
  );
}

interface CollibraTreeNode {
  item: ProjectKbItem;
  children: CollibraTreeNode[];
}

function buildCollibraForest(items: ProjectKbItem[]): CollibraTreeNode[] {
  const byAssetId = new Map<string, ProjectKbItem>();
  for (const i of items) {
    const id = i.metadata?.assetId;
    if (id) byAssetId.set(id, i);
  }
  const childrenByParent = new Map<string, ProjectKbItem[]>();
  const roots: ProjectKbItem[] = [];
  for (const i of items) {
    const parent = i.metadata?.parentAssetId;
    if (parent && byAssetId.has(parent)) {
      const list = childrenByParent.get(parent) ?? [];
      list.push(i);
      childrenByParent.set(parent, list);
    } else {
      roots.push(i);
    }
  }
  const walk = (item: ProjectKbItem): CollibraTreeNode => {
    const assetId = item.metadata?.assetId;
    const kids = assetId ? childrenByParent.get(assetId) ?? [] : [];
    return {
      item,
      children: kids
        .slice()
        .sort((a, b) => a.originalName.localeCompare(b.originalName))
        .map(walk),
    };
  };
  return roots
    .slice()
    .sort((a, b) => a.originalName.localeCompare(b.originalName))
    .map(walk);
}

function CollibraHierarchyRow({
  node,
  depth,
  selectedId,
  onSelect,
  expanded,
  onToggle,
  warningsByDocId,
}: {
  node: CollibraTreeNode;
  depth: number;
  selectedId: string | null;
  onSelect: (item: ProjectKbItem) => void;
  expanded: Set<string>;
  onToggle: (itemId: string) => void;
  warningsByDocId: Map<string, ProjectWarning[]>;
}) {
  const hasChildren = node.children.length > 0;
  const isOpen = expanded.has(node.item.itemId);
  const isSelected = selectedId === node.item.itemId;
  const warnings = warningsByDocId.get(node.item.documentId) ?? [];
  return (
    <div>
      <div
        className={`flex cursor-pointer items-center gap-1 rounded px-1 py-0.5 text-sm ${
          isSelected ? "bg-accent" : "hover:bg-muted/50"
        }`}
        style={{ paddingLeft: depth * 12 + 4 }}
        onClick={() => onSelect(node.item)}
      >
        {hasChildren ? (
          <button
            type="button"
            onClick={(e) => {
              e.stopPropagation();
              onToggle(node.item.itemId);
            }}
            className="flex h-4 w-4 shrink-0 items-center justify-center text-muted-foreground"
          >
            {isOpen ? (
              <ChevronDownIcon className="h-3.5 w-3.5" />
            ) : (
              <ChevronRightIcon className="h-3.5 w-3.5" />
            )}
          </button>
        ) : (
          <span className="inline-block w-4" />
        )}
        <FileTextIcon className="h-3.5 w-3.5 shrink-0 text-muted-foreground" />
        <span className="truncate flex-1">
          {node.item.originalName.replace(/\.md$/, "")}
        </span>
        {warnings.length > 0 && <WarningCountBadge warnings={warnings} />}
      </div>
      {hasChildren && isOpen && (
        <div>
          {node.children.map((c) => (
            <CollibraHierarchyRow
              key={c.item.itemId}
              node={c}
              depth={depth + 1}
              selectedId={selectedId}
              onSelect={onSelect}
              expanded={expanded}
              onToggle={onToggle}
              warningsByDocId={warningsByDocId}
            />
          ))}
        </div>
      )}
    </div>
  );
}

function CollibraDomainPane({
  groupKey,
  items,
  projectId,
  onDelete,
  warningsByDocId,
}: {
  groupKey: string;
  items: ProjectKbItem[];
  projectId: string;
  onDelete: (item: ProjectKbItem) => void;
  warningsByDocId: Map<string, ProjectWarning[]>;
}) {
  const forest = useMemo(() => buildCollibraForest(items), [items]);
  const initialSelected = forest[0]?.item ?? null;
  const [selectedId, setSelectedId] = useState<string | null>(
    initialSelected?.itemId ?? null
  );
  const [expanded, setExpanded] = useState<Set<string>>(() => {
    const s = new Set<string>();
    for (const r of forest) s.add(r.item.itemId);
    return s;
  });

  useEffect(() => {
    setSelectedId(forest[0]?.item.itemId ?? null);
    setExpanded(new Set(forest.map((r) => r.item.itemId)));
  }, [groupKey, forest]);

  const findNode = (
    nodes: CollibraTreeNode[],
    itemId: string
  ): ProjectKbItem | null => {
    for (const n of nodes) {
      if (n.item.itemId === itemId) return n.item;
      const found = findNode(n.children, itemId);
      if (found) return found;
    }
    return null;
  };

  const selected =
    (selectedId && findNode(forest, selectedId)) ?? forest[0]?.item ?? null;

  if (!selected) {
    return (
      <div className="flex h-full items-center justify-center text-sm text-muted-foreground">
        This domain has no imported assets.
      </div>
    );
  }

  function toggle(itemId: string) {
    setExpanded((prev) => {
      const next = new Set(prev);
      if (next.has(itemId)) next.delete(itemId);
      else next.add(itemId);
      return next;
    });
  }

  const totalAssets = items.length;

  return (
    <div className="flex h-full">
      <div className="w-64 shrink-0 overflow-auto border-r p-2">
        <div className="px-1 py-1 mb-1 text-[10px] uppercase tracking-wide text-muted-foreground border-b">
          Assets ({totalAssets})
        </div>
        {forest.map((n) => (
          <CollibraHierarchyRow
            key={n.item.itemId}
            node={n}
            depth={0}
            selectedId={selected.itemId}
            onSelect={(item) => setSelectedId(item.itemId)}
            expanded={expanded}
            onToggle={toggle}
            warningsByDocId={warningsByDocId}
          />
        ))}
      </div>
      <div className="flex-1 min-w-0 overflow-hidden">
        <Viewer
          key={selected.itemId}
          item={selected}
          projectId={projectId}
          onDelete={onDelete}
          warnings={warningsByDocId.get(selected.documentId) ?? []}
        />
      </div>
    </div>
  );
}

// ----- Main panel -----

export function ProjectKbPanel({ project }: { project: ProjectDetail }) {
  const upload = useUploadKbFiles(project.id);
  const deleteItem = useDeleteKbItem(project.id);
  const deleteFolder = useDeleteKbFolder(project.id);

  const filesInputRef = useRef<HTMLInputElement>(null);
  const folderInputRef = useRef<HTMLInputElement>(null);
  // Folder the next picker result should be uploaded into.
  const uploadTargetRef = useRef<string>("");

  const [uploadFolders, setUploadFolders] = useState<string[]>([]);
  const [expanded, setExpanded] = useState<Set<string>>(new Set());
  const [selectedFolder, setSelectedFolder] = useState<string>("");
  const [selectedItemId, setSelectedItemId] = useState<string | null>(null);
  // Path of the folder whose children should show the inline "new folder" input, or null.
  const [newFolderAt, setNewFolderAt] = useState<string | null>(null);
  const [newFolderName, setNewFolderName] = useState("");

  const { data: integrations } = useIntegrationCredentials();
  const confluenceConnected = integrations?.confluence.connected ?? false;
  const collibraConnected = integrations?.collibra.connected ?? false;

  const { data: docWarnings } = useWarnings(project.id, {
    targetType: "document",
  });
  const warningsByDocId = useMemo(() => {
    const map = new Map<string, ProjectWarning[]>();
    for (const w of docWarnings ?? []) {
      const list = map.get(w.targetId) ?? [];
      list.push(w);
      map.set(w.targetId, list);
    }
    return map;
  }, [docWarnings]);

  const [warningFilter, setWarningFilter] = useState<
    "all" | "any" | "error"
  >("all");
  const [confluenceOpen, setConfluenceOpen] = useState(false);
  const [collibraOpen, setCollibraOpen] = useState(false);
  const [selectedSourceId, setSelectedSourceId] = useState<string | null>(null);
  useEffect(() => {
    if (selectedItemId) setSelectedSourceId(null);
  }, [selectedItemId]);

  const filterActive = warningFilter !== "all";

  const filteredKbItems = useMemo(() => {
    if (warningFilter === "all") return project.kbItems;
    return project.kbItems.filter((i) => {
      const list = warningsByDocId.get(i.documentId) ?? [];
      if (list.length === 0) return false;
      if (warningFilter === "error") return list.some((w) => w.level === "error");
      return true;
    });
  }, [project.kbItems, warningFilter, warningsByDocId]);

  const uploadItems = useMemo(
    () =>
      filteredKbItems.filter(
        (i) =>
          i.origin !== "confluence_page" &&
          i.origin !== "collibra_glossary" &&
          i.origin !== "collibra_data_product"
      ),
    [filteredKbItems]
  );
  // All confluence items across the project (unfiltered) so a click on a
  // confluence-page item resolves its descendant hierarchy in the right pane.
  const allConfluenceItems = useMemo(
    () => project.kbItems.filter((i) => i.origin === "confluence_page"),
    [project.kbItems]
  );


  // When filtering, suppress virtual (empty) folders to avoid showing placeholders.
  const uploadTree = useMemo(
    () => buildTree(uploadItems, filterActive ? [] : uploadFolders),
    [uploadItems, uploadFolders, filterActive]
  );

  const selectedItem = useMemo(
    () =>
      project.kbItems.find((i) => i.itemId === selectedItemId) ?? null,
    [project.kbItems, selectedItemId]
  );

  const selectedWarnings = useMemo(
    () => (selectedItem ? warningsByDocId.get(selectedItem.documentId) ?? [] : []),
    [warningsByDocId, selectedItem]
  );

  function toggle(path: string) {
    setExpanded((prev) => {
      const next = new Set(prev);
      if (next.has(path)) next.delete(path);
      else next.add(path);
      return next;
    });
  }

  function expandPath(path: string) {
    if (!path) return;
    const parts = path.split("/").filter(Boolean);
    const acc: string[] = [];
    setExpanded((prev) => {
      const next = new Set(prev);
      for (const p of parts) {
        acc.push(p);
        next.add(acc.join("/"));
      }
      return next;
    });
  }

  async function groupedUpload(items: DroppedFile[]) {
    const groups = new Map<string, File[]>();
    for (const it of items) {
      const key = it.folderPath ?? "";
      const list = groups.get(key) ?? [];
      list.push(it.file);
      groups.set(key, list);
    }
    for (const [folderPath, files] of groups) {
      await upload.mutateAsync({
        files,
        folderPath: folderPath || undefined,
      });
      if (folderPath) expandPath(folderPath);
    }
  }

  async function handleFilesInput(e: ChangeEvent<HTMLInputElement>) {
    const files = e.target.files;
    if (!files) return;
    const target = uploadTargetRef.current;
    const items: DroppedFile[] = Array.from(files)
      .filter((f) => hasAcceptedExt(f.name))
      .map((file) => ({ file, folderPath: target || null }));
    e.target.value = "";
    await groupedUpload(items);
  }

  async function handleFolderInput(e: ChangeEvent<HTMLInputElement>) {
    const files = e.target.files;
    if (!files) return;
    const items = collectFromFolderInput(files, uploadTargetRef.current || null);
    e.target.value = "";
    await groupedUpload(items);
  }

  function openUploadFiles(target: string) {
    uploadTargetRef.current = target;
    if (target) expandPath(target);
    filesInputRef.current?.click();
  }

  function openUploadFolder(target: string) {
    uploadTargetRef.current = target;
    if (target) expandPath(target);
    folderInputRef.current?.click();
  }

  function openNewFolder(target: string) {
    setNewFolderAt(target);
    setNewFolderName("");
    if (target) expandPath(target);
  }

  function submitNewFolder() {
    const parent = newFolderAt;
    const name = newFolderName.trim();
    setNewFolderAt(null);
    setNewFolderName("");
    if (parent === null || !name) return;
    const path = parent ? `${parent}/${name}` : name;
    setUploadFolders((prev) => (prev.includes(path) ? prev : [...prev, path]));
    expandPath(path);
    setSelectedFolder(path);
  }

  async function handleRootDrop(e: DragEvent<HTMLDivElement>) {
    e.preventDefault();
    const dropped = await collectDrop(e.dataTransfer, null);
    if (dropped.length > 0) await groupedUpload(dropped);
  }

  async function onDeleteItem(item: ProjectKbItem) {
    if (!confirm(`Delete "${item.originalName}"?`)) return;
    await deleteItem.mutateAsync(item.itemId);
    if (selectedItemId === item.itemId) setSelectedItemId(null);
  }

  function collectFolderItems(folder: TreeFolder): ProjectKbItem[] {
    const out: ProjectKbItem[] = [...folder.items];
    for (const child of folder.children.values()) {
      out.push(...collectFolderItems(child));
    }
    return out;
  }

  function collectFolderPaths(folder: TreeFolder): string[] {
    const out: string[] = [folder.path];
    for (const child of folder.children.values()) {
      out.push(...collectFolderPaths(child));
    }
    return out;
  }

  async function onDeleteFolder(folder: TreeFolder) {
    const items = collectFolderItems(folder);
    const msg =
      items.length === 0
        ? `Delete folder "${folder.name}"?`
        : `Delete folder "${folder.name}" and its ${items.length} file${items.length === 1 ? "" : "s"}?`;
    if (!confirm(msg)) return;
    if (items.length > 0) {
      await deleteFolder.mutateAsync(folder.path);
    }
    const removedPaths = new Set(collectFolderPaths(folder));
    setUploadFolders((prev) => prev.filter((p) => !removedPaths.has(p)));
    if (selectedItemId && items.some((i) => i.itemId === selectedItemId)) {
      setSelectedItemId(null);
    }
    if (removedPaths.has(selectedFolder)) setSelectedFolder("");
  }

  const uploadMenuProps = {
    onUploadFiles: openUploadFiles,
    onUploadFolder: openUploadFolder,
    onNewFolder: (t: string) => openNewFolder(t),
  };

  const renderNewFolderInput = () => (
    <Input
      autoFocus
      value={newFolderName}
      onChange={(e) => setNewFolderName(e.target.value)}
      onKeyDown={(e) => {
        if (e.key === "Enter") submitNewFolder();
        if (e.key === "Escape") {
          setNewFolderAt(null);
          setNewFolderName("");
        }
      }}
      onBlur={submitNewFolder}
      placeholder="Folder name"
      className="h-7 text-xs"
    />
  );

  return (
    <div className="flex gap-4 h-[70vh] min-h-[400px]">
      <div className="w-72 shrink-0 flex flex-col rounded-lg border overflow-hidden">
        <input
          ref={filesInputRef}
          type="file"
          multiple
          accept=".md,.txt,.csv"
          className="hidden"
          onChange={handleFilesInput}
        />
        <input
          ref={folderInputRef}
          type="file"
          multiple
          // @ts-expect-error non-standard attributes for folder selection
          webkitdirectory=""
          directory=""
          className="hidden"
          onChange={handleFolderInput}
        />

        {__WARNINGS_FF__ && (
          <div className="flex items-center gap-1 border-b px-2 py-1 text-[11px]">
            <span className="text-muted-foreground">Filter:</span>
            {(
              [
                ["all", "All"],
                ["any", "With warnings"],
                ["error", "Errors"],
              ] as const
            ).map(([v, label]) => (
              <button
                key={v}
                type="button"
                className={
                  "rounded border px-1.5 py-0.5 " +
                  (warningFilter === v ? "bg-primary text-primary-foreground" : "")
                }
                onClick={() => setWarningFilter(v)}
              >
                {label}
              </button>
            ))}
          </div>
        )}

        <div
          className="flex-1 overflow-auto p-1"
          onDragOver={(e) => e.preventDefault()}
          onDrop={handleRootDrop}
          onClick={(e) => {
            if (e.target === e.currentTarget) setSelectedFolder("");
          }}
        >
          <div className="flex items-center justify-between px-1 py-1 mb-1 border-b">
            <span className="text-[10px] uppercase tracking-wide text-muted-foreground px-1">
              Upload
            </span>
            <AddMenus target="" compact {...uploadMenuProps} />
          </div>

          {newFolderAt === "" && (
            <div className="px-2 py-1">{renderNewFolderInput()}</div>
          )}

          <TreeNode
            folder={uploadTree}
            depth={0}
            expanded={expanded}
            toggle={toggle}
            selected={selectedItemId}
            onSelectItem={(item) => setSelectedItemId(item.itemId)}
            selectedFolder={selectedFolder}
            onSelectFolder={setSelectedFolder}
            onDropInto={async (path, files) => {
              const remapped = files.map((f) => ({
                ...f,
                folderPath:
                  [path, f.folderPath].filter(Boolean).join("/") || null,
              }));
              await groupedUpload(remapped);
            }}
            addMenuProps={uploadMenuProps}
            newFolderAt={newFolderAt}
            renderNewFolderInput={renderNewFolderInput}
            onDeleteItem={onDeleteItem}
            onDeleteFolder={onDeleteFolder}
            warningsByDocId={warningsByDocId}
          />

          {uploadItems.length === 0 && uploadFolders.length === 0 && (
            <div className="p-3 text-xs text-muted-foreground italic">
              No uploads yet. Drop files or use Upload.
            </div>
          )}

          {confluenceConnected && (
            <>
              <div className="mt-4 flex items-center justify-between px-1 py-1 mb-1 border-b">
                <span className="text-[10px] uppercase tracking-wide text-muted-foreground px-1">
                  Confluence
                </span>
                <Button
                  type="button"
                  variant="ghost"
                  size="xs"
                  onClick={() => setConfluenceOpen(true)}
                  className="h-6 px-1 text-[10px]"
                >
                  <PlusIcon className="mr-1 h-3 w-3" />
                  Add
                </Button>
              </div>
              <ProjectSourcesList
                projectId={project.id}
                sources={(project.sources ?? []).filter(
                  (s) => s.kind === "confluence_page"
                )}
                selectedSourceId={selectedSourceId}
                onSelectSource={(id) => {
                  setSelectedSourceId(id);
                  setSelectedItemId(null);
                }}
              />
            </>
          )}

          {collibraConnected && (
            <>
              <div className="mt-4 flex items-center justify-between px-1 py-1 mb-1 border-b">
                <span className="text-[10px] uppercase tracking-wide text-muted-foreground px-1">
                  Collibra
                </span>
                <Button
                  type="button"
                  variant="ghost"
                  size="xs"
                  onClick={() => setCollibraOpen(true)}
                  className="h-6 px-1 text-[10px]"
                >
                  <PlusIcon className="mr-1 h-3 w-3" />
                  Add
                </Button>
              </div>
              <ProjectSourcesList
                projectId={project.id}
                sources={(project.sources ?? []).filter(
                  (s) =>
                    s.kind === "collibra_glossary" ||
                    s.kind === "collibra_data_product"
                )}
                selectedSourceId={selectedSourceId}
                onSelectSource={(id) => {
                  setSelectedSourceId(id);
                  setSelectedItemId(null);
                }}
              />
            </>
          )}

          <ConfluenceImportDialog
            projectId={project.id}
            open={confluenceOpen}
            onOpenChange={setConfluenceOpen}
          />
          <CollibraImportDialog
            projectId={project.id}
            open={collibraOpen}
            onOpenChange={setCollibraOpen}
          />

        </div>
      </div>

      <div className="flex-1 rounded-lg border overflow-hidden flex flex-col">
        {selectedSourceId && !selectedItem ? (
          (() => {
            const source = (project.sources ?? []).find(
              (s) => s.id === selectedSourceId
            );
            if (!source) {
              return (
                <div className="flex flex-1 items-center justify-center text-sm text-muted-foreground">
                  Source not found.
                </div>
              );
            }
            const sourceItems = project.kbItems.filter(
              (i) => i.sourceId === source.id
            );
            const job = source.latestJob;
            const body =
              sourceItems.length === 0 ? (
                <div className="flex flex-1 items-center justify-center text-sm text-muted-foreground">
                  {job?.status === "pending" || job?.status === "running"
                    ? `Importing "${source.displayName}"…`
                    : job?.status === "failed"
                      ? "No items imported — last import failed."
                      : "No items imported yet."}
                </div>
              ) : source.kind === "confluence_page" ? (
                (() => {
                  const root =
                    sourceItems.find(
                      (i) => !i.metadata || i.metadata.isRoot !== false
                    ) ?? sourceItems[0];
                  return (
                    <ConfluenceRootPane
                      key={source.id}
                      rootItem={root}
                      allConfluenceItems={sourceItems}
                      projectId={project.id}
                      onDelete={onDeleteItem}
                      warningsByDocId={warningsByDocId}
                    />
                  );
                })()
              ) : (
                <CollibraDomainPane
                  key={source.id}
                  groupKey={source.id}
                  items={sourceItems}
                  projectId={project.id}
                  onDelete={onDeleteItem}
                  warningsByDocId={warningsByDocId}
                />
              );
            return (
              <>
                <div className="flex-1 min-h-0 overflow-hidden">{body}</div>
                <SourceSyncStatus projectId={project.id} source={source} />
              </>
            );
          })()
        ) : selectedItem ? (
          (() => {
            const itemSource =
              (project.sources ?? []).find(
                (s) => s.id === selectedItem.sourceId
              ) ?? null;
            const body =
              selectedItem.origin === "confluence_page" &&
              (!selectedItem.metadata ||
                selectedItem.metadata.isRoot !== false) ? (
                <ConfluenceRootPane
                  key={selectedItem.itemId}
                  rootItem={selectedItem}
                  allConfluenceItems={allConfluenceItems}
                  projectId={project.id}
                  onDelete={onDeleteItem}
                  warningsByDocId={warningsByDocId}
                />
              ) : (
                <Viewer
                  key={selectedItem.itemId}
                  item={selectedItem}
                  projectId={project.id}
                  onDelete={onDeleteItem}
                  warnings={selectedWarnings}
                />
              );
            return (
              <>
                <div className="flex-1 min-h-0 overflow-hidden">{body}</div>
                {itemSource && (
                  <SourceSyncStatus projectId={project.id} source={itemSource} />
                )}
              </>
            );
          })()
        ) : (
          <div className="flex flex-1 items-center justify-center text-sm text-muted-foreground">
            Select a file to view it.
          </div>
        )}
      </div>
    </div>
  );
}
