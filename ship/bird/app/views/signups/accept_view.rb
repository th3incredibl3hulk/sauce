# frozen_string_literal: true

module Signups
  # AcceptView — seed-admin signup form.
  #
  # Workspace name, slug, and email are shown as static text (read-only display)
  # because the operator chose them when issuing the signup link. Only password
  # and password_confirmation are editable.
  class AcceptView < ApplicationView
    include SharedClasses

    def initialize(invite:, tenant:, form_action:, errors: {})
      @invite      = invite
      @tenant      = tenant
      @form_action = form_action
      @errors      = errors
    end

    def view_template
      content_for(:title, "Set up #{@tenant.name} — Finch")
      div(class: AUTH_SHELL) do
        # Left: form
        div(class: AUTH_FORM_COL) do
          p(class: AUTH_EYEBROW) { "Workspace setup" }
          h1(class: AUTH_TITLE) { "Create your admin account" }

          if @errors[:session]
            p(class: "text-sm text-destructive mb-4 p-3 rounded border border-destructive/30 bg-destructive/5") { @errors[:session] }
          end

          p(class: "block md:hidden text-sm text-muted mb-6") do
            plain "You're the first admin for "
            span(class: "text-foreground font-medium") { @tenant.name }
            plain "."
          end

          # Static workspace info — name is the primary "you're setting up X"
          # affordance; slug is secondary metadata rendered in mono to read as
          # an identifier rather than copy.
          div(class: "mb-6 p-4 rounded border border-foreground/10 bg-foreground/5") do
            p(class: "text-[10px] tracking-[0.14em] uppercase text-muted/80 font-mono mb-2") { "Workspace" }
            p(class: "text-base font-semibold tracking-tight text-foreground leading-none mb-1.5") { @tenant.name }
            p(class: "text-xs font-mono text-muted") { "/#{@tenant.slug}/" }
          end

          form(
            action: @form_action,
            method: "post",
            data: { turbo: "false" }
          ) do
            input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)

            # Email — static display (the operator chose this address). Not
            # an <input readonly> because the address is not user-editable;
            # presenting it as a styled input would suggest otherwise.
            div(class: AUTH_FIELD) do
              p(class: AUTH_LABEL) { "Admin email" }
              p(id: "account_email", class: "text-sm text-foreground/90 py-1") { @invite.email }
              p(class: AUTH_HELPER) { "Set when the workspace was created. You'll sign in with this address." }
            end

            # Password field
            div(class: AUTH_FIELD) do
              password_attrs = {
                type:         "password",
                id:           "account_password",
                name:         "account[password]",
                class:        AUTH_INPUT,
                required:     true,
                autofocus:    true,
                autocomplete: "new-password"
              }
              if @errors[:password]
                password_attrs[:"aria-invalid"]       = "true"
                password_attrs[:"aria-describedby"]   = "account_password_error"
              end
              label(for: "account_password", class: AUTH_LABEL) { "Password" }
              input(**password_attrs)
              p(class: AUTH_HELPER) { "At least #{Account::PASSWORD_MIN_LENGTH} characters." }
              if @errors[:password]
                p(id: "account_password_error", class: FIELD_ERROR) { @errors[:password] }
              end
            end

            # Password confirmation field
            div(class: AUTH_FIELD) do
              confirm_attrs = {
                type:         "password",
                id:           "account_password_confirmation",
                name:         "account[password_confirmation]",
                class:        AUTH_INPUT,
                required:     true,
                autocomplete: "new-password"
              }
              if @errors[:password_confirmation]
                confirm_attrs[:"aria-invalid"]     = "true"
                confirm_attrs[:"aria-describedby"] = "account_password_confirmation_error"
              end
              label(for: "account_password_confirmation", class: AUTH_LABEL) { "Confirm password" }
              input(**confirm_attrs)
              if @errors[:password_confirmation]
                p(id: "account_password_confirmation_error", class: FIELD_ERROR) { @errors[:password_confirmation] }
              end
            end

            button(type: "submit", class: AUTH_SUBMIT) { "Create account" }
          end
        end

        # Hairline divider
        div(class: AUTH_DIVIDER, aria: { hidden: "true" })

        # Right: brand statement
        div(class: AUTH_BRAND_COL) do
          p(class: AUTH_BRAND_EYEBROW) { "Context Engine" }
          h2(class: AUTH_BRAND_HEADING) do
            "Your team's knowledge, structured and shared."
          end
          p(class: AUTH_BRAND_BODY) do
            "Finch gives your team a single ground truth — connect sources, surface context, and let your agents work from what you actually know."
          end
        end
      end
    end
  end
end
