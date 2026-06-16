# frozen_string_literal: true

module Settings
  module Team
    class InviteFormSectionComponent < ApplicationView
      WRAPPER = "flex flex-col md:flex-row gap-3 items-start"
      FIELD   = "flex-1"
      LABEL   = "block text-xs font-medium tracking-[0.12em] uppercase text-muted mb-2"
      INPUT   = "w-full border border-foreground/15 rounded px-3 py-2.5 bg-transparent text-foreground focus:outline-none focus:border-accent transition-colors"
      SELECT  = "w-full border border-foreground/15 rounded px-3 py-2.5 bg-transparent text-foreground focus:outline-none focus:border-accent transition-colors"
      SUBMIT  = "inline-flex items-center justify-center bg-accent text-background font-medium px-5 py-2.5 rounded text-sm tracking-wide hover:bg-accent/90 focus:outline-none transition-colors"
      ERROR   = "text-xs text-red-500 mt-1"

      def initialize(form:)
        @form = form
      end

      def view_template
        div(id: "team-invite-form") do
          form(action: "/settings/team_invites", method: "post") do
            input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)

            div(class: WRAPPER) do
              div(class: FIELD) do
                label(for: "invite_email", class: LABEL) { "Email" }
                input(
                  type: "email",
                  id: "invite_email",
                  name: "invite[email]",
                  value: @form.email.to_s,
                  class: INPUT,
                  placeholder: "teammate@example.com"
                )
                if @form.errors[:email].any?
                  p(class: ERROR) { @form.errors[:email].first }
                end
              end

              div(class: FIELD) do
                label(for: "invite_role", class: LABEL) { "Role" }
                select(id: "invite_role", name: "invite[role]", class: SELECT) do
                  Account.roles.each_key do |role_key|
                    option(value: role_key, selected: @form.role == role_key ? "" : nil) { role_key.capitalize }
                  end
                end
                if @form.errors[:role].any?
                  p(class: ERROR) { @form.errors[:role].first }
                end
              end

              div do
                # Spacer label to align the button with input fields.
                label(class: LABEL) { raw "&nbsp;".html_safe }
                button(type: "submit", class: SUBMIT) { "Send invite" }
              end
            end
          end
        end
      end
    end
  end
end
