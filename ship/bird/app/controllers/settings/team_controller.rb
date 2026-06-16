# frozen_string_literal: true

module Settings
  class TeamController < ApplicationController
    # CSRF: redirect back to /settings/team rather than the app-wide /projects
    # default (rule-of-two convention; defer SettingsLikeRescue concern).
    rescue_from ActionController::InvalidAuthenticityToken do |_e|
      redirect_to "/settings/team", flash: { alert: SESSION_EXPIRED_MSG }
    end

    def show
      authorize! Account, to: :view_team?

      admin = current_account.admin?
      limit = 200
      members = current_tenant.accounts.order(:email).limit(limit).to_a
      if admin
        pending_invites = current_tenant.invites.pending.order(created_at: :desc).limit(limit).to_a
        invites_truncated = pending_invites.size == limit
      else
        pending_invites = []
        invites_truncated = false
      end

      # TODO: members_truncated has an off-by-one: fires when members.size == limit
      # (200) even if none are hidden (i.e. exactly 200 exist). Proper fix: fetch
      # limit+1 and pop the extra, or query COUNT(*) separately before .limit.
      render Settings::TeamView.new(
        current_account:    current_account,
        members:            members,
        pending_invites:    pending_invites,
        flash_alert:        flash[:alert],
        flash_notice:       flash[:notice],
        members_truncated:  members.size == limit,
        invites_truncated:  invites_truncated,
        viewer_is_admin:    admin
      )
    end
  end
end
