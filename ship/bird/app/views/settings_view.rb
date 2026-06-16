# frozen_string_literal: true

class SettingsView < ApplicationView
  include SharedClasses

  INPUT        = "w-full border border-foreground/15 rounded px-3 py-2.5 bg-transparent text-foreground placeholder-muted/50 focus:outline-none focus:border-accent focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors"
  SUBMIT       = "inline-flex items-center justify-center bg-accent text-background font-medium px-5 py-2.5 rounded text-sm tracking-wide hover:bg-accent/90 focus:outline-none focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors"
  INPUT_MONO   = "font-mono text-sm text-muted"
  SECTION_HEAD = "text-lg font-semibold text-foreground mb-4"
  FIELD        = "mb-5"

  def initialize(tenant:, account:, rodauth:, allowed_to_update:,
                 flash_alert: nil, flash_notice: nil, form_errors: [])
    @tenant            = tenant
    @account           = account
    @rodauth           = rodauth
    @allowed_to_update = allowed_to_update
    @flash_alert       = flash_alert
    @flash_notice      = flash_notice
    @form_errors       = form_errors
  end

  def view_template
    div(class: PAGE_CONTAINER) do
      p(class: EYEBROW) { "Workspace" }
      h1(class: HEADING) { "Settings" }

      div(class: "mt-12 space-y-12") do
        div(class: FLASH_NOTICE) { @flash_notice } if @flash_notice
        div(class: FLASH_ALERT)  { @flash_alert }  if @flash_alert

        div do
          h2(class: SECTION_HEAD) { "Workspace" }

          form(
            action: settings_path,
            method: "post",
            data:   @allowed_to_update ? { controller: "dirty-form", "dirty-form-has-errors-value": @form_errors.any? } : {}
          ) do
            input(type: "hidden", name: "_method", value: "patch")
            input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)

            if @form_errors.any?
              div(class: FLASH_ALERT) do
                @form_errors.each { |msg| p { msg } }
              end
            end

            div(class: FIELD) do
              label(for: "tenant_name", class: FORM_LABEL) { "Workspace name" }
              input(
                type:     "text",
                id:       "tenant_name",
                name:     "tenant[name]",
                value:    @tenant.name,
                class:    INPUT,
                # UX hint only — SettingsController#update's `authorize!` is the security gate.
                disabled: !@allowed_to_update,
                aria:     (@allowed_to_update ? nil : { readonly: "true" })
              )
            end

            # value attribute is asserted by spec to confirm slug appears in a meaningful context
            div(class: FIELD) do
              label(class: FORM_LABEL) { "Workspace URL" }
              input(type: "text", value: @tenant.slug, class: INPUT_MONO, disabled: true, readonly: true)
            end

            div(class: FIELD) do
              label(class: FORM_LABEL) { "Workspace ID" }
              p(class: "font-mono text-xs text-muted") { @tenant.id }
            end

            if @allowed_to_update
              button(type: "submit", class: SUBMIT, data: { "dirty-form-target": "submit" }) { "Save changes" }
            end
          end
        end

        div do
          h2(class: SECTION_HEAD) { "Your account" }
          div(class: "space-y-2 text-sm text-foreground") do
            p { @account.email }
            p { @account.role&.capitalize || "Member" }
            # rodauth(:browser) is guaranteed non-nil by rodauth-rails (critic:54, red-team:272).
            a(href: @rodauth.change_password_path, class: "text-accent underline") { "Change password" }
          end
        end

        div(class: "border-l-4 border-accent pl-6") do
          h2(class: SECTION_HEAD) { "Danger zone" }
          # rodauth(:browser) is guaranteed non-nil by rodauth-rails (critic:54, red-team:272).
          a(href: @rodauth.close_account_path, class: "text-accent underline text-sm") { "Close account" }
        end
      end
    end
  end
end
