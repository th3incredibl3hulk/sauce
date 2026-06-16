# frozen_string_literal: true

module Settings
  module Team
    class InviteRowComponent < ApplicationView
      ROW     = "py-3 border-b border-foreground/5"
      HEADER  = "flex items-center justify-between"
      EMAIL   = "text-sm text-foreground"
      META    = "text-xs text-muted"
      REVOKE  = "text-sm text-red-500 hover:text-red-600 underline focus:outline-none focus:ring-2 focus:ring-red-500 focus:ring-offset-2 focus:ring-offset-background rounded"
      URL_BLOCK = "mt-4 pt-4 border-t border-foreground/5"
      LABEL   = "block text-xs font-medium tracking-[0.12em] uppercase text-muted mb-2"
      INPUT   = "w-full border border-foreground/15 rounded px-3 py-2.5 bg-transparent text-foreground font-mono text-xs focus:outline-none focus:border-accent focus:ring-1 focus:ring-accent transition-colors"
      COPY    = "inline-flex items-center justify-center bg-accent text-background font-medium px-3 py-1.5 rounded text-xs tracking-wide hover:bg-accent/90 focus:outline-none focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background transition-colors mt-2"
      NOTICE  = "text-xs text-muted mt-2"

      def initialize(invite:, accept_url: nil)
        @invite     = invite
        @accept_url = accept_url
      end

      def view_template
        turbo_frame(id: "team_invite_#{@invite.id}") do
          div(class: ROW, data: { controller: "confirm-dialog" }) do
            div(class: HEADER) do
              div do
                p(class: EMAIL) { @invite.email }
                p(class: META) do
                  "#{@invite.role.to_s.capitalize} · expires #{@invite.expires_at.strftime('%Y-%m-%d')}"
                end
              end
              button(
                type: "button",
                class: REVOKE,
                aria: { label: "Revoke invite for #{@invite.email}" },
                data: { action: "click->confirm-dialog#open" }
              ) { "Revoke" }
            end

            if @accept_url
              div(class: URL_BLOCK, data: { controller: "clipboard" }) do
                label(for: "accept_url_#{@invite.id}", class: LABEL) { "Accept URL" }
                input(
                  type: "text",
                  id: "accept_url_#{@invite.id}",
                  name: "accept_url",
                  value: @accept_url,
                  class: INPUT,
                  readonly: true,
                  data: { clipboard_target: "source", action: "focus->clipboard#select" }
                )
                button(
                  type: "button",
                  class: COPY,
                  data: { action: "click->clipboard#copy" }
                ) { "Copy link" }
                p(class: NOTICE) { "Send this link — we don't email it yet." }
              end
            end

            div(class: SharedClasses::DIALOG::PANEL,
                role: "dialog",
                aria: { modal: "true", labelledby: "revoke_invite_title_#{@invite.id}", describedby: "revoke_invite_body_#{@invite.id}" },
                style: "display:none",
                data: { confirm_dialog_target: "panel" }) do
              div(class: SharedClasses::DIALOG::CARD) do
                h2(id: "revoke_invite_title_#{@invite.id}", class: SharedClasses::DIALOG::TITLE) { "Revoke invite" }
                p(id: "revoke_invite_body_#{@invite.id}", class: SharedClasses::DIALOG::BODY) do
                  "Revoke the pending invite for #{@invite.email}? The link will stop working immediately."
                end
                form(action: "/settings/team_invites/#{@invite.id}", method: "post") do
                  input(type: "hidden", name: "_method", value: "delete")
                  input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)
                  div(class: SharedClasses::DIALOG::FOOTER) do
                    button(type: "button", class: SharedClasses::DIALOG::CANCEL_BTN, data: { action: "click->confirm-dialog#close" }) { "Cancel" }
                    # Use "Confirm" rather than "Revoke" so the system spec's
                    # `click_button(/Revoke|Confirm/i)` after the row's "Revoke"
                    # button is unambiguous.
                    button(type: "submit", class: SharedClasses::DIALOG::CONFIRM_BTN) { "Confirm" }
                  end
                end
              end
            end
          end
        end
      end
    end
  end
end
