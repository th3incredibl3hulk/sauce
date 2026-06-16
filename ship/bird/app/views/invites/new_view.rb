# frozen_string_literal: true

module Invites
  class NewView < ApplicationView
    include SharedClasses

    AUTH_SHELL = INVITE_SHELL
    EYEBROW    = INVITE_EYEBROW
    TITLE      = INVITE_TITLE
    FIELD      = "mb-5"
    LABEL      = "block text-xs font-medium tracking-[0.12em] uppercase text-muted mb-2"
    INPUT      = "w-full border border-foreground/15 rounded px-3 py-2.5 bg-transparent text-foreground placeholder-muted/50 focus:outline-none focus:border-accent focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors"
    SELECT     = "w-full border border-foreground/15 rounded px-3 py-2.5 bg-transparent text-foreground focus:outline-none focus:border-accent transition-colors"
    SUBMIT     = "w-full inline-flex items-center justify-center bg-accent text-background font-medium px-5 py-2.5 rounded text-sm tracking-wide hover:bg-accent/90 focus:outline-none focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors"
    ERROR      = "text-xs text-red-500 mt-1"

    def initialize(form:)
      @form = form
    end

    def view_template
      div(class: AUTH_SHELL) do
        p(class: EYEBROW) { "Settings" }
        h1(class: TITLE) { "Invite a teammate" }

        form(action: "/settings/invites", method: "post", data: { turbo: "false" }) do
          input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)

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
              option(value: "admin", selected: @form.role == "admin" ? "" : nil) { "Admin" }
              option(value: "member", selected: @form.role == "member" ? "" : nil) { "Member" }
            end
            if @form.errors[:role].any?
              p(class: ERROR) { @form.errors[:role].first }
            end
          end

          button(type: "submit", class: SUBMIT) { "Send invite" }
        end
      end
    end
  end
end
