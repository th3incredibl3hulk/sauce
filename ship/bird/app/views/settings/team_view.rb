# frozen_string_literal: true

module Settings
  class TeamView < ApplicationView
    include SharedClasses

    SHELL    = "max-w-5xl mx-auto w-full px-8 md:px-14 py-16"
    EYEBROW  = "text-xs tracking-[0.18em] uppercase text-muted mb-4 font-mono"
    TITLE    = "text-3xl font-semibold tracking-tight text-foreground mb-8"
    SECTION  = "mb-16"
    SECTION_HEADING = "text-xs font-medium tracking-[0.12em] uppercase text-muted mb-4"
    TABLE    = "w-full text-sm border-collapse"
    TH       = "text-left text-xs font-medium tracking-[0.12em] uppercase text-muted py-2 pr-4 border-b border-foreground/10"
    EMPTY    = "text-muted text-sm py-8 text-center"
    TRUNCATION_HINT = "text-xs text-muted mb-3"

    def initialize(current_account:, members:, pending_invites:, flash_alert: nil, flash_notice: nil,
                   members_truncated: false, invites_truncated: false, viewer_is_admin:)
      @current_account   = current_account
      @members           = members
      @pending_invites   = pending_invites
      @flash_alert       = flash_alert
      @flash_notice      = flash_notice
      @members_truncated = members_truncated
      @invites_truncated = invites_truncated
      @viewer_is_admin   = viewer_is_admin
    end

    def view_template
      div(class: SHELL) do
        p(class: EYEBROW) { "Workspace" }
        h1(class: TITLE) { "Team" }

        # Persistent flash slot, used for inline error feedback from
        # turbo_stream responses (e.g. last-admin guard, role invalid).
        div(id: "flash-alert", role: "status") do
          if @flash_alert
            div(class: FLASH_ALERT) { @flash_alert }
          end
        end

        # Persistent notice slot for success messages (e.g. "Invite sent.").
        # Filled by turbo_stream.replace from TeamInvitesController#create
        # OR by redirect-with-flash[:notice] on the initial GET.
        render Settings::Team::FlashNoticeComponent.new(message: @flash_notice)

        # Members section
        div(class: SECTION) do
          h2(class: SECTION_HEADING) { "Members" }
          p(class: TRUNCATION_HINT) { "Showing first 200 — full pagination coming soon" } if @members_truncated
          render_members_table
        end

        if @viewer_is_admin
          # Invite form
          div(class: SECTION) do
            h2(class: SECTION_HEADING) { "Invite a teammate" }
            render Settings::Team::InviteFormSectionComponent.new(form: InviteForm.new)
          end
        end

        if @viewer_is_admin
          # Pending invites
          div(class: SECTION) do
            h2(class: SECTION_HEADING) { "Pending invites" }
            p(class: TRUNCATION_HINT) { "Showing first 200 — full pagination coming soon" } if @invites_truncated
            # Empty-state lives in a sibling frame, NOT inside #team_invites_list.
            # The turbo_stream append target is #team_invites_list; if the empty
            # `<p>` were nested inside it, an append would push the new invite
            # row beneath the "No pending invites" text rather than replacing it.
            # Visibility is controlled by the `hidden:` prop on initial render and
            # by turbo_stream.replace on revoke/empty transitions.
            render Settings::Team::InvitesEmptyStateComponent.new(hidden: @pending_invites.any?)
            div(id: "team_invites_list") do
              @pending_invites.each do |invite|
                render Settings::Team::InviteRowComponent.new(invite: invite)
              end
            end
          end
        end
      end
    end

    private

    def admin_count
      @admin_count ||= @members.count { |m| m.role == "admin" }
    end

    def render_members_table
      if @members.empty?
        p(class: EMPTY) { "No members yet." }
        return
      end
      div do
        @members.each do |account|
          render Settings::Team::MemberRowComponent.new(
            account:         account,
            current_account: @current_account,
            only_admin:      admin_count == 1 && account.role == "admin",
            viewer_is_admin: @viewer_is_admin
          )
        end
      end
    end
  end
end
