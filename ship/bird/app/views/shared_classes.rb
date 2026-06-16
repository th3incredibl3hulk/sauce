# frozen_string_literal: true

# SharedClasses — Tailwind utility-class constants shared across Phlex views.
#
# Include in any ApplicationView subclass to get access to the constants below.
module SharedClasses
  PAGE_CONTAINER = "mx-auto max-w-6xl px-6 md:px-12 pt-14 pb-24"
  EYEBROW        = "text-[10px] tracking-[0.18em] uppercase text-muted mb-4"
  HEADING        = "text-3xl font-semibold tracking-tight text-foreground"
  FLASH_ALERT  = "border-l-4 border-accent bg-foreground/5 px-6 py-4 text-sm text-foreground mb-6"
  FLASH_NOTICE = "border-l-4 border-foreground/40 bg-foreground/5 px-6 py-4 text-sm text-foreground mb-6"
  FORM_LABEL   = "block text-xs font-medium tracking-[0.12em] uppercase text-muted mb-2"

  ACTIONS_WRAP = "flex items-center gap-3"

  EMPTY_WRAP  = "text-center py-16"
  EMPTY_HEAD  = "text-sm font-medium text-foreground/30"
  EMPTY_SUB   = "mt-1.5 text-xs text-foreground/25"
  ALERT_WRAP  = "border-l-4 border-accent bg-foreground/5 px-6 py-4 text-sm text-foreground"

  # Shared across invites views (new, issued, index).
  INVITE_SHELL   = "max-w-4xl mx-auto w-full px-8 md:px-14 py-16"
  INVITE_EYEBROW = "text-xs tracking-[0.18em] uppercase text-muted mb-4 font-mono"
  INVITE_TITLE   = "text-3xl font-semibold tracking-tight text-foreground mb-8"

  # Shared across auth views (login, signup, invite acceptance).
  AUTH_SHELL    = "max-w-4xl mx-auto w-full px-8 md:px-14 py-16 grid grid-cols-1 md:grid-cols-[1fr_1px_1fr] gap-12 md:gap-0"
  AUTH_FORM_COL = "flex flex-col justify-center md:pr-14"
  AUTH_DIVIDER  = "hidden md:block bg-foreground/10 self-stretch"
  AUTH_BRAND_COL = "hidden md:flex flex-col justify-center md:pl-14"

  AUTH_EYEBROW  = "text-xs tracking-[0.18em] uppercase text-muted mb-4 font-mono"
  AUTH_TITLE    = "text-3xl font-semibold tracking-tight text-foreground mb-8"
  AUTH_FIELD    = "mb-5"
  AUTH_LABEL    = "block text-xs font-medium tracking-[0.12em] uppercase text-muted mb-2"
  AUTH_INPUT    = "w-full border border-foreground/15 rounded px-3 py-2.5 bg-transparent text-foreground placeholder-muted/50 focus:outline-none focus:border-accent focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors disabled:opacity-60 disabled:cursor-not-allowed"
  AUTH_SUBMIT   = "w-full inline-flex items-center justify-center bg-accent text-background font-medium px-5 py-2.5 rounded text-sm tracking-wide hover:bg-accent/90 focus:outline-none focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors"
  AUTH_FOOTER   = "mt-6 text-sm text-muted"
  AUTH_FOOTER_LNK = "text-accent hover:underline"
  AUTH_HELPER   = "text-xs text-muted mt-1"

  AUTH_BRAND_EYEBROW = "text-xs tracking-[0.18em] uppercase text-muted font-mono mb-6"
  AUTH_BRAND_HEADING = "text-4xl font-bold tracking-tight text-foreground leading-tight mb-4"
  AUTH_BRAND_BODY    = "text-base text-muted leading-relaxed"
  BRAND_BODY         = AUTH_BRAND_BODY

  FIELD_ERROR = "text-xs text-red-500 mt-1"

  # Shared table primitives.
  TABLE_FRAME   = "w-full text-sm border-collapse"
  TABLE_TH      = "text-left text-xs font-medium tracking-[0.12em] uppercase text-muted py-2 pr-4 border-b border-foreground/10"
  TABLE_TD      = "py-3 pr-4 border-b border-foreground/5 text-foreground"
  TABLE_EMPTY   = "text-muted text-sm py-8 text-center"

  module DIALOG
    PANEL       = "fixed inset-0 z-50 items-center justify-center bg-foreground/50"
    CARD        = "bg-background text-foreground p-10 rounded border border-foreground/15 max-w-lg w-full m-auto"
    TITLE       = "text-2xl font-semibold tracking-tight mb-4"
    BODY        = "text-sm text-muted mb-8"
    FOOTER      = "flex justify-end gap-3"
    CANCEL_BTN  = "inline-flex items-center justify-center border border-foreground/15 px-5 py-2 rounded text-sm hover:bg-foreground/5 focus:outline-none focus:ring-2 focus:ring-foreground/20 focus:ring-offset-2 focus:ring-offset-background transition-colors"
    CONFIRM_BTN = "inline-flex items-center justify-center bg-red-600 text-white font-medium px-5 py-2 rounded text-sm tracking-wide hover:bg-red-700 focus:outline-none focus:ring-2 focus:ring-red-600 focus:ring-offset-2 focus:ring-offset-background transition-colors"
  end
end
