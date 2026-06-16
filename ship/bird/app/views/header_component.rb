# frozen_string_literal: true

# HeaderComponent — site-wide top bar.
# Shows account email + tenant name + user-menu dropdown when logged in;
# "Sign in" link when anonymous.
class HeaderComponent < ApplicationView
  include SharedClasses

  BAR        = "sticky top-0 z-20 border-b border-foreground/10 px-8 md:px-14 py-4 flex items-center justify-between bg-background"
  BRAND      = "inline-flex items-center gap-2.5"
  BRAND_NAME = "font-mono text-sm tracking-[0.18em] uppercase text-foreground font-medium"
  RIGHT      = "flex items-center gap-5"
  SIGNIN_LNK = "text-xs tracking-[0.18em] uppercase text-accent hover:underline focus:outline-none"
  TENANT     = "font-mono text-xs tracking-[0.14em] text-foreground/40 truncate max-w-[12rem]"
  SEP        = "text-foreground/15 select-none font-mono text-xs"

  # Trigger
  TRIGGER       = "group inline-flex items-center gap-2 min-w-0 focus:outline-none " \
                  "focus-visible:ring-1 focus-visible:ring-accent/40 rounded-sm px-1 py-0.5 " \
                  "hover:bg-foreground/5 transition-colors"
  TRIGGER_EMAIL = "font-mono text-xs tracking-[0.14em] text-muted truncate max-w-[14rem] " \
                  "group-hover:text-foreground transition-colors"
  CARET         = "font-mono text-[0.65rem] text-foreground/40 transition-transform"

  # Panel — starts closed via Tailwind `hidden` (display:none). Matches
  # dropdown_controller.js convention. JS toggles this single class.
  PANEL         = "absolute right-0 top-full mt-2 min-w-[16rem] " \
                  "bg-background border border-foreground/15 shadow-lg " \
                  "py-1 z-30 hidden"

  # Menu rows
  MENU_HEADER   = "px-3 py-2 font-mono text-[0.7rem] tracking-[0.12em] text-muted/80 select-none"
  MENU_HEADER_2 = "font-mono text-[0.65rem] tracking-[0.18em] text-foreground/40 uppercase"
  MENU_SEP      = "border-t border-foreground/10 my-1"
  MENU_ITEM     = "block w-full text-left px-3 py-2 " \
                  "font-mono text-xs tracking-[0.14em] uppercase text-muted " \
                  "hover:bg-foreground/5 hover:text-foreground " \
                  "focus:outline-none focus:bg-foreground/5 focus:text-foreground " \
                  "transition-colors"

  def initialize(account: nil, tenant: nil)
    @account = account
    @tenant = tenant
  end

  def view_template
    header(class: BAR) do
      a(href: "/projects", class: BRAND) do
        img(src: "/icon.png", alt: "", width: "20", height: "20", class: "h-5 w-5", **{ "aria-hidden": "true" })
        span(class: BRAND_NAME) { "Context Engine" }
      end

      div(class: RIGHT) do
        if @account
          render_authenticated
        else
          render_anonymous
        end
      end
    end
  end

  private

  def render_authenticated
    if @tenant
      span(
        class: TENANT,
        title: @tenant.name,
        aria: { label: "Active workspace: #{@tenant.name}" },
        data: { testid: "tenant-name" }
      ) { @tenant.name }
    end

    span(class: SEP, aria: { hidden: "true" }) { "|" }

    # User-menu wrapper — Stimulus controller binding + declarative event
    # wiring per design §5. The `data-action` routes window keydown and
    # click events to the controller declaratively (no raw addEventListener).
    div(
      class: "relative",
      data: {
        controller: "user-menu",
        action: "keydown@window->user-menu#closeOnEscape click@window->user-menu#closeOnOutsideClick",
        testid: "user-menu"
      }
    ) do
      # Trigger button
      button(
        type: "button",
        class: TRIGGER,
        id: "user-menu-trigger",
        aria: {
          haspopup: "menu",
          expanded: "false",
          controls: "user-menu-panel"
        },
        title: @account.email.to_s,
        data: {
          testid: "user-menu-trigger",
          user_menu_target: "trigger",
          action: "click->user-menu#toggle"
        }
      ) do
        span(class: TRIGGER_EMAIL, data: { testid: "account-email" }) { @account.email.to_s }
        span(
          class: CARET,
          aria: { hidden: "true" },
          data: { user_menu_target: "caret" }
        ) { "v" }
      end

      # Panel (hidden by default; JS toggles the `hidden` class)
      div(
        class: PANEL,
        role: "menu",
        id: "user-menu-panel",
        aria: { labelledby: "user-menu-trigger" },
        data: {
          testid: "user-menu-panel",
          user_menu_target: "panel"
        }
      ) do
        render_menu_contents
      end
    end
  end

  def render_menu_contents
    # Header row — full (untruncated) email + tenant name for context
    div(class: MENU_HEADER, role: "presentation") do
      div { @account.email.to_s }
      if @tenant
        div(class: MENU_HEADER_2, data: { testid: "user-menu-tenant" }) { @tenant.name }
      end
    end

    # Settings — visible to all logged-in users. Non-admins land on a page
    # that only exposes self-service (password change); admin-only sections
    # are gated server-side. See sauce-c6zs.
    div(class: MENU_SEP, role: "separator")
    a(
      href: settings_team_path,
      class: MENU_ITEM,
      role: "menuitem",
      data: { testid: "team-link" }
    ) { "Team" }
    a(
      href: settings_path,
      class: MENU_ITEM,
      role: "menuitem",
      data: { testid: "settings-link" }
    ) { "Settings" }

    # Sign out (always present)
    form(
      action: "/logout",
      method: "post",
      data: { turbo: "false", action: "submit->user-menu#disableOnSubmit" }
    ) do
      input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)
      button(type: "submit", class: MENU_ITEM, role: "menuitem") { "Sign out" }
    end
  end

  def render_anonymous
    a(href: "/login", class: SIGNIN_LNK) { "Sign in" }
  end
end
