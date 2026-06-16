import { createRootRoute, Link, Outlet } from "@tanstack/react-router";
import { TooltipProvider } from "@/components/ui/tooltip";
import { Separator } from "@/components/ui/separator";

declare const __SKILLS_FF__: boolean;
declare const __ONTOLOGIES_FF__: boolean;

export const Route = createRootRoute({
  component: RootLayout,
});

function NavLink({
  to,
  children,
}: {
  to: string;
  children: React.ReactNode;
}) {
  return (
    <Link
      to={to}
      className="flex items-center gap-2 rounded-lg px-3 py-2 text-sm font-medium text-muted-foreground transition-colors hover:bg-accent hover:text-accent-foreground [&.active]:bg-accent [&.active]:text-accent-foreground"
    >
      {children}
    </Link>
  );
}

function RootLayout() {
  return (
    <TooltipProvider>
      <div className="flex h-screen">
        <nav className="flex w-56 shrink-0 flex-col border-r bg-card p-4">
          <h1 className="px-2 text-base font-semibold tracking-tight mb-4">
            Context Studio
          </h1>
          <Separator className="mb-4" />
          <div className="flex flex-col gap-1">
            <NavLink to="/projects">Projects</NavLink>
            {__ONTOLOGIES_FF__ && <NavLink to="/ontologies">Ontologies</NavLink>}
            {__SKILLS_FF__ && <NavLink to="/skills">Skills</NavLink>}
            <NavLink to="/settings">Settings</NavLink>
          </div>
        </nav>
        <main className="flex-1 overflow-auto bg-background p-8">
          <Outlet />
        </main>
      </div>
    </TooltipProvider>
  );
}
