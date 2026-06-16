import { useState } from "react";
import {
  useMarketplaceSettings,
  useUpdateMarketplaceSettings,
} from "../lib/queries";
import type { MarketplaceSettings } from "../lib/types";
import { Switch } from "@/components/ui/switch";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Popover, PopoverTrigger, PopoverContent } from "@/components/ui/popover";
import { Store } from "lucide-react";
import { cn } from "@/lib/utils";

export function MarketplaceButton() {
  const { data: settings } = useMarketplaceSettings();
  if (!settings) return null;

  return (
    <Popover>
      <PopoverTrigger
        render={
          <Button variant="outline" size="lg">
            <Store className="size-4" />
            <span>Marketplace</span>
            <span
              className={cn(
                "ml-1 size-2 rounded-full",
                settings.enabled ? "bg-emerald-500" : "bg-muted-foreground/40"
              )}
              aria-label={settings.enabled ? "Enabled" : "Disabled"}
            />
          </Button>
        }
      />
      <PopoverContent className="w-[420px] max-w-[90vw]">
        <MarketplaceConfigForm settings={settings} />
      </PopoverContent>
    </Popover>
  );
}

function MarketplaceConfigForm({ settings }: { settings: MarketplaceSettings }) {
  const update = useUpdateMarketplaceSettings();
  const [name, setName] = useState(settings.marketplaceName);
  const [desc, setDesc] = useState(settings.description ?? "");
  const [owner, setOwner] = useState(settings.ownerName ?? "");
  const [email, setEmail] = useState(settings.ownerEmail ?? "");
  const [copied, setCopied] = useState<string | null>(null);

  const dirty =
    name !== settings.marketplaceName ||
    desc !== (settings.description ?? "") ||
    owner !== (settings.ownerName ?? "") ||
    email !== (settings.ownerEmail ?? "");

  const copy = async (text: string, tag: string) => {
    await navigator.clipboard.writeText(text);
    setCopied(tag);
    setTimeout(() => setCopied(null), 1500);
  };

  return (
    <div className="space-y-4">
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <h3 className="text-sm font-semibold">Skill marketplace</h3>
          <p className="text-xs text-muted-foreground">
            Expose all Published skills to Claude Code.
          </p>
        </div>
        <div className="flex shrink-0 items-center gap-2">
          <span className="text-xs text-muted-foreground">
            {settings.enabled ? "Enabled" : "Disabled"}
          </span>
          <Switch
            checked={settings.enabled}
            onCheckedChange={(v) => update.mutate({ enabled: v })}
          />
        </div>
      </div>

      {settings.enabled && settings.marketplaceUrl ? (
        <div className="space-y-3">
          <CopyRow
            label="Marketplace URL"
            value={settings.marketplaceUrl}
            onCopy={() => copy(settings.marketplaceUrl!, "url")}
            copied={copied === "url"}
          />
          <CopyRow
            label="Claude Code command"
            value={`/plugin marketplace add ${settings.marketplaceUrl}`}
            onCopy={() =>
              copy(`/plugin marketplace add ${settings.marketplaceUrl}`, "cmd")
            }
            copied={copied === "cmd"}
          />
        </div>
      ) : (
        <p className="rounded border bg-muted/40 px-3 py-2 text-xs text-muted-foreground">
          Enable the marketplace to get a shareable URL.
        </p>
      )}

      <div className="grid gap-3 border-t pt-4">
        <div className="grid gap-1.5">
          <Label className="text-xs">Marketplace name</Label>
          <Input value={name} onChange={(e) => setName(e.target.value)} />
        </div>
        <div className="grid gap-1.5">
          <Label className="text-xs">Description</Label>
          <Input value={desc} onChange={(e) => setDesc(e.target.value)} />
        </div>
        <div className="grid gap-1.5">
          <Label className="text-xs">Owner name</Label>
          <Input value={owner} onChange={(e) => setOwner(e.target.value)} />
        </div>
        <div className="grid gap-1.5">
          <Label className="text-xs">Owner email</Label>
          <Input value={email} onChange={(e) => setEmail(e.target.value)} />
        </div>
        <Button
          size="sm"
          disabled={!dirty || update.isPending}
          onClick={() =>
            update.mutate({
              marketplaceName: name,
              description: desc || null,
              ownerName: owner || null,
              ownerEmail: email || null,
            })
          }
        >
          {update.isPending ? "Saving…" : "Save"}
        </Button>
      </div>
    </div>
  );
}

function CopyRow({
  label,
  value,
  onCopy,
  copied,
}: {
  label: string;
  value: string;
  onCopy: () => void;
  copied: boolean;
}) {
  return (
    <div className="grid gap-1.5">
      <div className="flex items-center justify-between">
        <Label className="text-xs">{label}</Label>
        <Button size="sm" variant="ghost" className="h-6 px-2 text-xs" onClick={onCopy}>
          {copied ? "Copied" : "Copy"}
        </Button>
      </div>
      <code className="block rounded border bg-muted px-2 py-1.5 font-mono text-xs break-all">
        {value}
      </code>
    </div>
  );
}
