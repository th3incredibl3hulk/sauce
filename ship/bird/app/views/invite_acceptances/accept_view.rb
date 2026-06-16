# frozen_string_literal: true

module InviteAcceptances
  # AcceptView — invite acceptance form. Split-screen layout matching the auth
  # pages (login/signup). Rendered by InviteAcceptancesController#show and on
  # POST validation failures.
  class AcceptView < ApplicationView
    include SharedClasses

    def initialize(invite:, tenant:, form_action:, errors: {})
      @invite = invite
      @tenant = tenant
      @form_action = form_action
      @errors = errors
    end

    def view_template
      content_for(:title, "Join #{@tenant.name} — Finch")
      div(class: AUTH_SHELL) do
        # Left: form
        div(class: AUTH_FORM_COL) do
          p(class: AUTH_EYEBROW) { "Invitation" }
          h1(class: AUTH_TITLE) { "Join #{@tenant.name}" }
          if @errors[:session]
            p(class: "text-sm text-destructive mb-4 p-3 rounded border border-destructive/30 bg-destructive/5") { @errors[:session] }
          end
          p(class: "block md:hidden text-sm text-muted mb-6") { "You've been invited to #{@tenant.name}. Create your account to get started." }

          form(
            action: @form_action,
            method: "post",
            data: { turbo: "false" }
          ) do
            input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)

            # Email is locked to invite.email so the invitee can't redirect the
            # token to a different address. The service uses invite.email
            # server-side regardless of submitted params, so readonly is for
            # UX clarity — not a trust boundary. `disabled` was previously set
            # alongside `readonly`; it has been removed because disabled inputs
            # do not submit at all and the redundancy implied confused intent.
            div(class: AUTH_FIELD) do
              label(for: "account_email", class: AUTH_LABEL) { "Email" }
              input(
                type: "email",
                id: "account_email",
                name: "account[email]",
                value: @invite.email,
                class: AUTH_INPUT,
                readonly: true
              )
              p(class: AUTH_HELPER) { "This address was used to send your invite." }
            end

            # Password field
            div(class: AUTH_FIELD) do
              password_attrs = {
                type: "password",
                id: "account_password",
                name: "account[password]",
                class: AUTH_INPUT,
                required: true,
                autofocus: true,
                autocomplete: "new-password"
              }
              if @errors[:password]
                password_attrs[:"aria-invalid"] = "true"
                password_attrs[:"aria-describedby"] = "account_password_error"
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
                type: "password",
                id: "account_password_confirmation",
                name: "account[password_confirmation]",
                class: AUTH_INPUT,
                required: true,
                autocomplete: "new-password"
              }
              if @errors[:password_confirmation]
                confirm_attrs[:"aria-invalid"] = "true"
                confirm_attrs[:"aria-describedby"] = "account_password_confirmation_error"
              end
              label(for: "account_password_confirmation", class: AUTH_LABEL) { "Confirm password" }
              input(**confirm_attrs)
              if @errors[:password_confirmation]
                p(id: "account_password_confirmation_error", class: FIELD_ERROR) { @errors[:password_confirmation] }
              end
            end

            button(type: "submit", class: AUTH_SUBMIT) { "Accept invitation" }
          end

          p(class: AUTH_FOOTER) do
            plain "Already have an account? "
            a(href: "/login", class: AUTH_FOOTER_LNK) { "Sign in" }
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
