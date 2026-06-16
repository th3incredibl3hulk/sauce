# frozen_string_literal: true

# ChangePasswordView — Phlex view for the rodauth-browser change-password form.
class ChangePasswordView < ApplicationView
  include SharedClasses

  AUTH_SHELL    = "max-w-4xl mx-auto w-full px-8 md:px-14 py-16 grid grid-cols-1 md:grid-cols-[1fr_1px_1fr] gap-12 md:gap-0"
  FORM_COL      = "flex flex-col justify-center md:pr-14"
  DIVIDER       = "hidden md:block bg-foreground/10 self-stretch"
  BRAND_COL     = "hidden md:flex flex-col justify-center md:pl-14"

  EYEBROW_AUTH  = "text-xs tracking-[0.18em] uppercase text-muted mb-4 font-mono"
  TITLE         = "text-3xl font-semibold tracking-tight text-foreground mb-8"
  FIELD         = "mb-5"
  LABEL         = "block text-xs font-medium tracking-[0.12em] uppercase text-muted mb-2"
  INPUT         = "w-full border border-foreground/15 rounded px-3 py-2.5 bg-transparent text-foreground placeholder-muted/50 focus:outline-none focus:border-accent focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors"
  SUBMIT        = "w-full inline-flex items-center justify-center bg-accent text-background font-medium px-5 py-2.5 rounded text-sm tracking-wide hover:bg-accent/90 focus:outline-none focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors"

  BRAND_EYEBROW = "text-xs tracking-[0.18em] uppercase text-muted font-mono mb-6"
  BRAND_HEADING = "text-4xl font-bold tracking-tight text-foreground leading-tight mb-4"
  BRAND_BODY    = "text-base text-muted leading-relaxed"

  def initialize(rodauth:)
    @rodauth = rodauth
  end

  def view_template
    div(class: AUTH_SHELL) do
      # Left: form
      div(class: FORM_COL) do
        p(class: EYEBROW_AUTH) { "Account security" }
        h1(class: TITLE) { "Change password" }

        form(action: @rodauth.change_password_path, method: "post", data: { turbo: "false" }) do
          input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)

          div(class: FIELD) do
            label(for: "password", class: LABEL) { "Current password" }
            input(type: "password", id: "password", name: "password", class: INPUT, required: true,
                  autocomplete: "current-password")
          end

          div(class: FIELD) do
            label(for: "new-password", class: LABEL) { "New password" }
            input(type: "password", id: "new-password", name: "new-password", class: INPUT,
                  required: true, autocomplete: "new-password")
            if (err = @rodauth.field_error("new-password"))
              p(class: "mt-1 text-xs text-red-600", role: "alert") { err }
            end
          end

          button(type: "submit", class: SUBMIT) { "Update password" }
        end
      end

      # Hairline divider
      div(class: DIVIDER, aria: { hidden: "true" })

      # Right: security note
      div(class: BRAND_COL) do
        p(class: BRAND_EYEBROW) { "Good hygiene" }
        h2(class: BRAND_HEADING) do
          plain "Keep your"
          br
          plain "access secure."
        end
        p(class: BRAND_BODY) do
          "Use a strong, unique password. Your context and projects are only as safe as your credentials."
        end
      end
    end
  end
end
