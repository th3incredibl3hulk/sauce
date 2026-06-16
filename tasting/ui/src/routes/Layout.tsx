import { NavLink, Outlet, useNavigate } from "react-router-dom"
import { LayoutDashboard, FlaskConical, Plus, Settings } from "lucide-react"
import { cn } from "@/lib/utils"
import { Button } from "@/components/ui/button"
import { Separator } from "@/components/ui/separator"
import { HealthDot } from "@/components/app/HealthDot"

const NAV = [
  { to: "/", icon: LayoutDashboard, label: "Leaderboard",  exact: true },
  { to: "/runs",  icon: FlaskConical,   label: "Runs" },
  { to: "/cells", icon: Settings,       label: "Cells" },
]

function NavItem({ to, icon: Icon, label, exact }: { to: string; icon: typeof LayoutDashboard; label: string; exact?: boolean }) {
  return (
    <NavLink
      to={to}
      end={exact}
      className={({ isActive }) =>
        cn(
          "flex items-center gap-2.5 px-3 py-2 text-sm transition-colors",
          isActive
            ? "bg-primary/10 text-primary font-medium"
            : "text-muted-foreground hover:text-foreground hover:bg-accent/50"
        )
      }
    >
      <Icon className="size-4 shrink-0" />
      {label}
    </NavLink>
  )
}

export function Layout() {
  const navigate = useNavigate()

  return (
    <div className="flex h-screen overflow-hidden bg-background grain">
      {/* Sidebar */}
      <aside className="w-56 shrink-0 flex flex-col border-r border-border bg-sidebar overflow-hidden">
        {/* Brand */}
        <div className="px-4 py-5">
          <h1 className="font-heading text-lg font-semibold tracking-tight">
            Tasting
          </h1>
          <p className="text-xs text-muted-foreground mt-0.5">Benchmark Platform</p>
        </div>

        <div className="px-3 mb-3">
          <Button
            size="sm"
            className="w-full gap-2"
            onClick={() => navigate("/new")}
          >
            <Plus className="size-3.5" data-icon="inline-start" />
            New run
          </Button>
        </div>

        <Separator />

        {/* Navigation */}
        <nav className="flex-1 px-3 py-3 flex flex-col gap-0.5 overflow-y-auto">
          {NAV.map((item) => (
            <NavItem key={item.to} {...item} />
          ))}
        </nav>

        {/* Footer */}
        <div className="px-4 py-3 border-t border-border">
          <HealthDot />
        </div>
      </aside>

      {/* Main content */}
      <main className="flex-1 overflow-y-auto">
        <Outlet />
      </main>
    </div>
  )
}
