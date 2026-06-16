# frozen_string_literal: true

module Settings
  module Team
    class MemberRowComponent < ApplicationView
      ROW       = "flex items-center justify-between py-3 border-b border-foreground/5"
      EMAIL       = "text-sm text-foreground"
      ROLE        = "text-xs text-muted mt-0.5 tracking-wide"
      ROLE_ADMIN  = "text-xs text-foreground font-medium mt-0.5 tracking-[0.08em] uppercase"
      ACTIONS   = "relative"
      TRIGGER   = "px-2 py-1 text-muted hover:text-foreground focus:outline-none focus:ring-2 focus:ring-accent focus:ring-offset-2 focus:ring-offset-background rounded transition-colors"
      MENU      = "hidden absolute right-0 mt-1 min-w-[14rem] bg-background border border-foreground/15 rounded shadow-lg z-10"
      ITEM      = "block w-full text-left px-4 py-2 text-sm hover:bg-foreground/5 focus:outline-none focus:bg-foreground/5 disabled:opacity-40 disabled:cursor-not-allowed"

      def initialize(account:, current_account:, only_admin: false, viewer_is_admin:)
        @account         = account
        @current_account = current_account
        @only_admin      = only_admin
        @viewer_is_admin = viewer_is_admin
      end

      def view_template
        turbo_frame(id: "team_member_#{@account.id}") do
          # Outer confirm-dialog controller scopes the remove-member dialog.
          div(class: ROW, data: { controller: "confirm-dialog" }) do
            div do
              p(class: EMAIL) { @account.email }
              p(class: @account.role == "admin" ? ROLE_ADMIN : ROLE) do
                @account.role.to_s.capitalize
              end
            end
            if @viewer_is_admin
              div(class: ACTIONS, data: { controller: "dropdown" }) do
                button(
                  type: "button",
                  class: TRIGGER,
                  data: { action: "click->dropdown#toggle", dropdown_target: "trigger", test_id: "member-actions-trigger" },
                  aria: { label: "Member actions for #{@account.email}", expanded: "false", haspopup: "true" }
                ) { "⋯" }
                div(class: MENU, data: { dropdown_target: "menu" }) do
                  render_role_change_form
                  # Open the confirm dialog and close the dropdown so the menu's
                  # "Remove member" item is not still visible (and ambiguous)
                  # when the modal appears.
                  button(
                    type: "button",
                    class: ITEM,
                    data: { action: "click->confirm-dialog#open click->dropdown#close" },
                    disabled: self_target? ? "disabled" : nil
                  ) { "Remove member" }
                end
              end

              # Remove-member dialog panel — sibling of the dropdown, scoped to
              # the outer confirm-dialog controller on this row div.
              render_remove_dialog
            end
          end

          # Demote-confirm dialog lives in its own confirm-dialog controller
          # outside the dropdown so it persists when the dropdown closes.
          render_demote_dialog if @viewer_is_admin && @account.role == "admin"
        end
      end

      private

      def self_target?
        @current_account && @account.id == @current_account.id
      end

      def render_role_change_form
        if @account.role == "admin"
          render_demote_with_confirm
        else
          render_promote_form
        end
      end

      def render_promote_form
        disabled = self_target?
        form(action: "/settings/members/#{@account.id}", method: "post") do
          input(type: "hidden", name: "_method", value: "patch")
          input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)
          input(type: "hidden", name: "role", value: "admin")
          button(type: "submit", class: ITEM, disabled: disabled ? "" : nil) { "Make admin" }
        end
      end

      # Admin→member demotion is a consequential change so it gets its own
      # confirm dialog, matching the UX pattern for "Remove member".
      # The trigger uses confirm-dialog#openById so it can reach the demote
      # dialog wrapper (rendered outside the dropdown as a turbo_frame sibling)
      # without needing to be a DOM descendant of that controller.
      def render_demote_with_confirm
        disabled = self_target? || @only_admin
        button(
          type: "button",
          class: ITEM,
          disabled: disabled ? "" : nil,
          data: {
            action: "click->confirm-dialog#openById click->dropdown#close",
            confirm_dialog_target_id_param: "confirm-dialog-demote-#{@account.id}"
          }
        ) { "Make member" }
      end

      # Demote dialog panel — rendered outside the dropdown menu as a sibling
      # of the row so it is not hidden when the dropdown closes.
      def render_demote_dialog
        div(id: "confirm-dialog-demote-#{@account.id}",
            data: { controller: "confirm-dialog" }) do
          div(class: SharedClasses::DIALOG::PANEL,
              role: "dialog",
              aria: { modal: "true", labelledby: "demote_title_#{@account.id}", describedby: "demote_body_#{@account.id}" },
              style: "display:none",
              data: { confirm_dialog_target: "panel" }) do
            div(class: SharedClasses::DIALOG::CARD) do
              h2(id: "demote_title_#{@account.id}", class: SharedClasses::DIALOG::TITLE) { "Change role to Member" }
              p(id: "demote_body_#{@account.id}", class: SharedClasses::DIALOG::BODY) do
                "Remove admin access for #{@account.email}? They will keep workspace access but lose admin privileges."
              end
              form(action: "/settings/members/#{@account.id}", method: "post") do
                input(type: "hidden", name: "_method", value: "patch")
                input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)
                input(type: "hidden", name: "role", value: "member")
                div(class: SharedClasses::DIALOG::FOOTER) do
                  button(type: "button", class: SharedClasses::DIALOG::CANCEL_BTN, data: { action: "click->confirm-dialog#close" }) { "Cancel" }
                  button(type: "submit", class: SharedClasses::DIALOG::CONFIRM_BTN) { "Make member" }
                end
              end
            end
          end
        end
      end

      def render_remove_dialog
        div(class: SharedClasses::DIALOG::PANEL,
            role: "dialog",
            aria: { modal: "true", labelledby: "remove_member_title_#{@account.id}", describedby: "remove_member_body_#{@account.id}" },
            style: "display:none",
            data: { confirm_dialog_target: "panel" }) do
          div(class: SharedClasses::DIALOG::CARD) do
            h2(id: "remove_member_title_#{@account.id}", class: SharedClasses::DIALOG::TITLE) { "Remove member" }
            p(id: "remove_member_body_#{@account.id}", class: SharedClasses::DIALOG::BODY) do
              "Remove #{@account.email} from this workspace? They will lose access immediately."
            end
            form(action: "/settings/members/#{@account.id}", method: "post") do
              input(type: "hidden", name: "_method", value: "delete")
              input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)
              div(class: SharedClasses::DIALOG::FOOTER) do
                button(type: "button", class: SharedClasses::DIALOG::CANCEL_BTN, data: { action: "click->confirm-dialog#close" }) { "Cancel" }
                button(type: "submit", class: SharedClasses::DIALOG::CONFIRM_BTN) { "Remove" }
              end
            end
          end
        end
      end
    end
  end
end
