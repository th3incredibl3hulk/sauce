import { createFileRoute } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import {
  useIntegrationCredentials,
  useSaveIntegrationCredentials,
  useTestIntegrationCredentials,
} from "../lib/queries";
import type {
  CollibraConfigInput,
  ConfluenceConfigInput,
  IntegrationStatus,
  IntegrationsStatusMap,
  ConfluenceIntegrationFields,
  CollibraIntegrationFields,
} from "../lib/types";
import { Button } from "@/components/ui/button";
import {
  Card,
  CardHeader,
  CardTitle,
  CardDescription,
  CardContent,
} from "@/components/ui/card";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogDescription,
  DialogFooter,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Badge } from "@/components/ui/badge";
import { Tabs, TabsList, TabsTrigger, TabsContent } from "@/components/ui/tabs";
import collibraLogoUrl from "../assets/collibra.png";

export const Route = createFileRoute("/settings")({
  component: SettingsPage,
});

function ConnectedBadge({ status }: { status: IntegrationStatus }) {
  if (!status.connected) return null;
  return <Badge variant="default">Connected</Badge>;
}

function ConfluenceLogo({ className }: { className?: string }) {
  return (
    <svg
      viewBox="0 0 24 24"
      xmlns="http://www.w3.org/2000/svg"
      className={className}
      aria-hidden="true"
    >
      <title>Confluence</title>
      <path
        fill="#0052CC"
        d="M.87 18.257c-.248.382-.53.875-.763 1.245a.764.764 0 00.255 1.04l4.965 3.054a.764.764 0 001.058-.26c.199-.332.456-.763.735-1.221 1.974-3.258 3.966-2.853 7.554-1.18l4.915 2.338a.763.763 0 001.022-.39l2.37-5.353a.764.764 0 00-.382-1.001c-1.044-.482-3.121-1.461-4.985-2.364-6.673-3.246-12.356-3.06-16.744 4.094zM23.131 5.743c.249-.384.531-.876.765-1.245a.764.764 0 00-.256-1.04L18.675.404a.764.764 0 00-1.058.26c-.199.33-.456.763-.735 1.221-1.975 3.255-3.966 2.852-7.554 1.18L4.414.725a.764.764 0 00-1.02.39L1.023 6.468a.764.764 0 00.383 1.001c1.044.482 3.12 1.461 4.984 2.364 6.673 3.245 12.356 3.058 16.74-4.09z"
      />
    </svg>
  );
}

function CollibraLogo({ className }: { className?: string }) {
  return <img src={collibraLogoUrl} alt="Collibra" className={className} />;
}

function GithubLogo({ className }: { className?: string }) {
  return (
    <svg
      viewBox="0 0 24 24"
      xmlns="http://www.w3.org/2000/svg"
      className={className}
      aria-hidden="true"
    >
      <title>GitHub</title>
      <path
        fill="currentColor"
        d="M12 .297c-6.63 0-12 5.373-12 12 0 5.303 3.438 9.8 8.205 11.385.6.113.82-.258.82-.577 0-.285-.01-1.04-.015-2.04-3.338.724-4.042-1.61-4.042-1.61C4.422 18.07 3.633 17.7 3.633 17.7c-1.087-.744.084-.729.084-.729 1.205.084 1.838 1.236 1.838 1.236 1.07 1.835 2.809 1.305 3.495.998.108-.776.417-1.305.76-1.605-2.665-.3-5.466-1.332-5.466-5.93 0-1.31.465-2.38 1.235-3.22-.135-.303-.54-1.523.105-3.176 0 0 1.005-.322 3.3 1.23.96-.267 1.98-.399 3-.405 1.02.006 2.04.138 3 .405 2.28-1.552 3.285-1.23 3.285-1.23.645 1.653.24 2.873.12 3.176.765.84 1.23 1.91 1.23 3.22 0 4.61-2.805 5.625-5.475 5.92.42.36.81 1.096.81 2.22 0 1.606-.015 2.896-.015 3.286 0 .315.21.69.825.57C20.565 22.092 24 17.592 24 12.297c0-6.627-5.373-12-12-12"
      />
    </svg>
  );
}

function SettingsPage() {
  const { data, isLoading, error } = useIntegrationCredentials();

  return (
    <div className="max-w-5xl">
      <div className="mb-6">
        <h2 className="text-2xl font-semibold tracking-tight">Settings</h2>
        <p className="text-sm text-muted-foreground">
          Credentials for third-party integrations.
        </p>
      </div>

      {isLoading && <p className="text-sm text-muted-foreground">Loading…</p>}
      {error && (
        <p className="text-sm text-destructive">
          Failed to load settings: {(error as Error).message}
        </p>
      )}

      {data && (
        <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
          {[
            {
              provider: "confluence" as const,
              name: "Confluence",
              description: "Import pages from your Confluence Cloud instance.",
              logo: <ConfluenceLogo className="h-8 w-8" />,
            },
            {
              provider: "collibra" as const,
              name: "Collibra",
              description:
                "Import glossaries and data products from Collibra.",
              logo: <CollibraLogo className="h-8 w-8" />,
            },
          ]
            .sort((a, b) => {
              const ac = data[a.provider].connected ? 1 : 0;
              const bc = data[b.provider].connected ? 1 : 0;
              return bc - ac;
            })
            .map((i) => (
              <IntegrationCard
                key={i.provider}
                provider={i.provider}
                name={i.name}
                description={i.description}
                logo={i.logo}
                statuses={data}
              />
            ))}
          <ComingSoonCard
            name="GitHub"
            description="Clone repositories and import selected files into a project."
            logo={<GithubLogo className="h-8 w-8" />}
          />
        </div>
      )}
    </div>
  );
}

function CardShell({
  logo,
  name,
  description,
  rightSlot,
  children,
}: {
  logo: React.ReactNode;
  name: string;
  description: string;
  rightSlot?: React.ReactNode;
  children: React.ReactNode;
}) {
  return (
    <Card>
      <CardHeader>
        <div className="flex items-start gap-3">
          <div className="shrink-0">{logo}</div>
          <div className="min-w-0 flex-1">
            <div className="flex items-center justify-between gap-2">
              <CardTitle className="truncate">{name}</CardTitle>
              {rightSlot}
            </div>
            <CardDescription>{description}</CardDescription>
          </div>
        </div>
      </CardHeader>
      <CardContent className="flex items-center justify-between gap-3">
        {children}
      </CardContent>
    </Card>
  );
}

function ComingSoonCard({
  name,
  description,
  logo,
}: {
  name: string;
  description: string;
  logo: React.ReactNode;
}) {
  return (
    <CardShell
      logo={logo}
      name={name}
      description={description}
      rightSlot={<Badge variant="secondary">Coming soon</Badge>}
    >
      <Button disabled variant="outline">
        Connect
      </Button>
    </CardShell>
  );
}

function IntegrationCard({
  provider,
  name,
  description,
  logo,
  statuses,
}: {
  provider: "confluence" | "collibra";
  name: string;
  description: string;
  logo: React.ReactNode;
  statuses: IntegrationsStatusMap;
}) {
  const status = statuses[provider];
  const [open, setOpen] = useState(false);

  const ctaLabel = status.configured ? "Edit" : "Connect";

  return (
    <>
      <CardShell
        logo={logo}
        name={name}
        description={description}
        rightSlot={<ConnectedBadge status={status} />}
      >
        <Button onClick={() => setOpen(true)}>{ctaLabel}</Button>
        {status.lastError && (
          <p className="truncate text-xs text-destructive" title={status.lastError}>
            {status.lastError}
          </p>
        )}
      </CardShell>

      {provider === "confluence" ? (
        <ConfluenceDialog
          open={open}
          onOpenChange={setOpen}
          status={status}
        />
      ) : (
        <CollibraDialog open={open} onOpenChange={setOpen} status={status} />
      )}
    </>
  );
}

function useResetWhenOpen<T>(fresh: T, open: boolean): [T, (v: T) => void] {
  const [value, setValue] = useState<T>(fresh);
  useEffect(() => {
    if (open) setValue(fresh);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open]);
  return [value, setValue];
}

type TestOutcome =
  | { kind: "idle" }
  | { kind: "ok" }
  | { kind: "error"; message: string };

function DialogShell({
  open,
  onOpenChange,
  title,
  description,
  onSave,
  onTest,
  onDisconnect,
  canSave,
  canTest,
  canDisconnect,
  savePending,
  testPending,
  disconnectPending,
  testOutcome,
  children,
}: {
  open: boolean;
  onOpenChange: (v: boolean) => void;
  title: string;
  description: string;
  onSave: () => void;
  onTest: () => void;
  onDisconnect: () => void;
  canSave: boolean;
  canTest: boolean;
  canDisconnect: boolean;
  savePending: boolean;
  testPending: boolean;
  disconnectPending: boolean;
  testOutcome: TestOutcome;
  children: React.ReactNode;
}) {
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-lg">
        <DialogHeader>
          <DialogTitle>{title}</DialogTitle>
          <DialogDescription>{description}</DialogDescription>
        </DialogHeader>
        <div className="flex flex-col gap-3">{children}</div>
        {testOutcome.kind === "ok" && (
          <p className="text-xs text-emerald-600">Connection successful.</p>
        )}
        {testOutcome.kind === "error" && (
          <p className="text-xs text-destructive break-words">
            Connection failed: {testOutcome.message}
          </p>
        )}
        <DialogFooter className="flex items-center justify-between gap-2 sm:justify-between">
          <Button
            variant="ghost"
            className="text-destructive hover:bg-destructive/10 hover:text-destructive"
            onClick={onDisconnect}
            disabled={!canDisconnect || disconnectPending}
          >
            {disconnectPending ? "Disconnecting…" : "Disconnect"}
          </Button>
          <div className="flex gap-2">
            <Button
              variant="outline"
              onClick={onTest}
              disabled={testPending || !canTest}
            >
              {testPending ? "Testing…" : "Test connection"}
            </Button>
            <Button onClick={onSave} disabled={savePending || !canSave}>
              {savePending ? "Saving…" : "Save"}
            </Button>
          </div>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

function ConfluenceDialog({
  open,
  onOpenChange,
  status,
}: {
  open: boolean;
  onOpenChange: (v: boolean) => void;
  status: IntegrationStatus;
}) {
  const fields = status.fields as ConfluenceIntegrationFields;
  const save = useSaveIntegrationCredentials("confluence");
  const test = useTestIntegrationCredentials("confluence");
  const [form, setForm] = useResetWhenOpen<ConfluenceConfigInput>(
    {
      baseUrl: fields.baseUrl ?? "",
      email: fields.email ?? "",
      apiToken: "",
    },
    open
  );
  const [testOutcome, setTestOutcome] = useResetWhenOpen<TestOutcome>(
    { kind: "idle" },
    open
  );
  const [verifiedSignature, setVerifiedSignature] = useResetWhenOpen<string | null>(
    null,
    open
  );

  const buildPayload = (): ConfluenceConfigInput => {
    const payload: ConfluenceConfigInput = {
      baseUrl: form.baseUrl,
      email: form.email,
    };
    if (form.apiToken && form.apiToken.trim().length > 0) {
      payload.apiToken = form.apiToken;
    }
    return payload;
  };

  const currentSignature = JSON.stringify(buildPayload());
  const currentlyVerified =
    verifiedSignature !== null && verifiedSignature === currentSignature;

  const updateForm = (next: ConfluenceConfigInput) => {
    setForm(next);
    setTestOutcome({ kind: "idle" });
  };

  const hasMinFields =
    !!form.baseUrl?.trim() &&
    !!form.email?.trim() &&
    (!!form.apiToken?.trim() || fields.hasApiToken);

  const onSave = () =>
    save.mutate({ config: buildPayload(), markVerified: currentlyVerified });

  const onTest = async () => {
    const payload = buildPayload();
    const signature = JSON.stringify(payload);
    const result = await test.mutateAsync(payload);
    if (result.ok) {
      setTestOutcome({ kind: "ok" });
      setVerifiedSignature(signature);
    } else {
      setTestOutcome({
        kind: "error",
        message: result.error ?? "unknown error",
      });
      setVerifiedSignature(null);
    }
  };

  const onDisconnect = async () => {
    await save.mutateAsync({ config: null });
    onOpenChange(false);
  };

  return (
    <DialogShell
      open={open}
      onOpenChange={onOpenChange}
      title="Confluence"
      description="Cloud base URL + API token (Basic auth)."
      onSave={onSave}
      onTest={onTest}
      onDisconnect={onDisconnect}
      canSave={hasMinFields}
      canTest={hasMinFields}
      canDisconnect={status.configured}
      savePending={save.isPending}
      testPending={test.isPending}
      disconnectPending={save.isPending}
      testOutcome={testOutcome}
    >
      <div className="grid gap-1">
        <Label htmlFor="conf-base">Base URL</Label>
        <Input
          id="conf-base"
          placeholder="https://yourcompany.atlassian.net/wiki"
          value={form.baseUrl ?? ""}
          onChange={(e) => updateForm({ ...form, baseUrl: e.target.value })}
        />
      </div>
      <div className="grid gap-1">
        <Label htmlFor="conf-email">Email</Label>
        <Input
          id="conf-email"
          type="email"
          placeholder="you@company.com"
          value={form.email ?? ""}
          onChange={(e) => updateForm({ ...form, email: e.target.value })}
        />
      </div>
      <div className="grid gap-1">
        <Label htmlFor="conf-token">
          API token {fields.hasApiToken && "(stored · leave blank to keep)"}
        </Label>
        <Input
          id="conf-token"
          type="password"
          placeholder={fields.hasApiToken ? "••••••••" : "Atlassian API token"}
          value={form.apiToken ?? ""}
          onChange={(e) => updateForm({ ...form, apiToken: e.target.value })}
        />
      </div>
    </DialogShell>
  );
}

type CollibraAuthTab = "oauth" | "basic";

function pickDefaultCollibraTab(fields: CollibraIntegrationFields): CollibraAuthTab {
  if (fields.hasOauthClientSecret || fields.oauthClientId) return "oauth";
  if (fields.hasPassword || fields.username) return "basic";
  return "oauth";
}

function CollibraDialog({
  open,
  onOpenChange,
  status,
}: {
  open: boolean;
  onOpenChange: (v: boolean) => void;
  status: IntegrationStatus;
}) {
  const fields = status.fields as CollibraIntegrationFields;
  const save = useSaveIntegrationCredentials("collibra");
  const test = useTestIntegrationCredentials("collibra");
  const [tab, setTabState] = useResetWhenOpen<CollibraAuthTab>(
    pickDefaultCollibraTab(fields),
    open
  );
  const [form, setForm] = useResetWhenOpen<CollibraConfigInput>(
    {
      baseUrl: fields.baseUrl ?? "",
      oauthClientId: fields.oauthClientId ?? "",
      oauthClientSecret: "",
      username: fields.username ?? "",
      password: "",
    },
    open
  );
  const [testOutcome, setTestOutcome] = useResetWhenOpen<TestOutcome>(
    { kind: "idle" },
    open
  );
  const [verifiedSignature, setVerifiedSignature] = useResetWhenOpen<string | null>(
    null,
    open
  );

  const updateForm = (next: CollibraConfigInput) => {
    setForm(next);
    setTestOutcome({ kind: "idle" });
  };
  const setTab = (next: CollibraAuthTab) => {
    setTabState(next);
    setTestOutcome({ kind: "idle" });
  };

  const buildPayload = (): CollibraConfigInput => {
    const payload: CollibraConfigInput = { baseUrl: form.baseUrl };
    if (tab === "oauth") {
      payload.oauthClientId = form.oauthClientId;
      if (form.oauthClientSecret && form.oauthClientSecret.length > 0)
        payload.oauthClientSecret = form.oauthClientSecret;
      payload.username = "";
      payload.password = "";
    } else {
      payload.username = form.username;
      if (form.password && form.password.length > 0)
        payload.password = form.password;
      payload.oauthClientId = "";
      payload.oauthClientSecret = "";
    }
    return payload;
  };

  const hasMinFields = (() => {
    if (!form.baseUrl?.trim()) return false;
    if (tab === "oauth") {
      return (
        !!form.oauthClientId?.trim() &&
        (!!form.oauthClientSecret?.trim() || fields.hasOauthClientSecret)
      );
    }
    return (
      !!form.username?.trim() &&
      (!!form.password?.trim() || fields.hasPassword)
    );
  })();

  const currentSignature = JSON.stringify({ ...buildPayload(), __tab: tab });
  const currentlyVerified =
    verifiedSignature !== null && verifiedSignature === currentSignature;

  const onSave = () =>
    save.mutate({ config: buildPayload(), markVerified: currentlyVerified });
  const onTest = async () => {
    const payload = buildPayload();
    const signature = JSON.stringify({ ...payload, __tab: tab });
    const result = await test.mutateAsync(payload);
    if (result.ok) {
      setTestOutcome({ kind: "ok" });
      setVerifiedSignature(signature);
    } else {
      setTestOutcome({
        kind: "error",
        message: result.error ?? "unknown error",
      });
      setVerifiedSignature(null);
    }
  };
  const onDisconnect = async () => {
    await save.mutateAsync({ config: null });
    onOpenChange(false);
  };

  return (
    <DialogShell
      open={open}
      onOpenChange={onOpenChange}
      title="Collibra"
      description="Base URL + OAuth client credentials or username/password."
      onSave={onSave}
      onTest={onTest}
      onDisconnect={onDisconnect}
      canSave={hasMinFields}
      canTest={hasMinFields}
      canDisconnect={status.configured}
      savePending={save.isPending}
      testPending={test.isPending}
      disconnectPending={save.isPending}
      testOutcome={testOutcome}
    >
      <div className="grid gap-1">
        <Label htmlFor="col-base">Base URL</Label>
        <Input
          id="col-base"
          placeholder="https://yourcompany.collibra.com"
          value={form.baseUrl ?? ""}
          onChange={(e) => updateForm({ ...form, baseUrl: e.target.value })}
        />
      </div>

      <Tabs value={tab} onValueChange={(v) => setTab(v as CollibraAuthTab)}>
        <TabsList>
          <TabsTrigger value="oauth">OAuth</TabsTrigger>
          <TabsTrigger value="basic">Username / password</TabsTrigger>
        </TabsList>
        <TabsContent value="oauth" className="flex flex-col gap-3 pt-3">
          <div className="grid gap-1">
            <Label htmlFor="col-cid">Client id</Label>
            <Input
              id="col-cid"
              value={form.oauthClientId ?? ""}
              onChange={(e) =>
                updateForm({ ...form, oauthClientId: e.target.value })
              }
            />
          </div>
          <div className="grid gap-1">
            <Label htmlFor="col-csec">
              Client secret{" "}
              {fields.hasOauthClientSecret && "(stored · leave blank to keep)"}
            </Label>
            <Input
              id="col-csec"
              type="password"
              placeholder={fields.hasOauthClientSecret ? "••••••••" : ""}
              value={form.oauthClientSecret ?? ""}
              onChange={(e) =>
                updateForm({ ...form, oauthClientSecret: e.target.value })
              }
            />
          </div>
        </TabsContent>
        <TabsContent value="basic" className="flex flex-col gap-3 pt-3">
          <div className="grid gap-1">
            <Label htmlFor="col-user">Username</Label>
            <Input
              id="col-user"
              value={form.username ?? ""}
              onChange={(e) => updateForm({ ...form, username: e.target.value })}
            />
          </div>
          <div className="grid gap-1">
            <Label htmlFor="col-pass">
              Password {fields.hasPassword && "(stored · leave blank to keep)"}
            </Label>
            <Input
              id="col-pass"
              type="password"
              placeholder={fields.hasPassword ? "••••••••" : ""}
              value={form.password ?? ""}
              onChange={(e) => updateForm({ ...form, password: e.target.value })}
            />
          </div>
        </TabsContent>
      </Tabs>
    </DialogShell>
  );
}
