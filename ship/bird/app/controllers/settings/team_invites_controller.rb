# frozen_string_literal: true

module Settings
  class TeamInvitesController < ApplicationController
    rescue_from ActionController::InvalidAuthenticityToken do |_e|
      redirect_to "/settings/team", flash: { alert: SESSION_EXPIRED_MSG }
    end

    def create
      authorize! Invite, to: :create?

      form = InviteForm.new(invite_params)
      return render_form_with_errors(form) unless form.valid?

      # Snapshot the pending count BEFORE issuing the new invite so we can
      # decide whether the empty-state frame needs to be removed. If there
      # were already pending invites in the list, the empty-state was already
      # gone (hidden / removed by a prior create) and re-emitting the remove
      # action would be redundant noise for the client.
      prior_pending_count = current_tenant.invites.pending.count

      begin
        issued = InviteService.create_invite(
          tenant:  current_tenant,
          inviter: current_account,
          email:   form.email,
          role:    form.role
        )
      rescue ActiveRecord::RecordInvalid => e
        e.record.errors[:email].each { |msg| form.errors.add(:email, msg) }
        e.record.errors[:role].each  { |msg| form.errors.add(:role, msg) }
        return render_form_with_errors(form)
      end

      # Slug-bearing accept URL — `/invites/:tenant_slug/:token/accept`. The
      # raw token is only available on the just-created invite (the model
      # stores token_digest, not the raw token), so we surface it now via
      # the fresh-append row.
      streams = []
      # Only remove the empty-state frame if this is the FIRST pending invite —
      # otherwise the frame is already hidden/absent and a remove action is
      # redundant for the client.
      if prior_pending_count.zero?
        streams << turbo_stream.remove("team_invites_empty")
      end
      streams << turbo_stream.append(
        "team_invites_list",
        Settings::Team::InviteRowComponent.new(invite: issued.invite, accept_url: issued.accept_url)
      )
      streams << turbo_stream.replace(
        "team-invite-form",
        Settings::Team::InviteFormSectionComponent.new(form: InviteForm.new)
      )
      # Surface a user-visible "Invite sent." notice without a full reload.
      streams << turbo_stream.replace(
        "flash-notice",
        Settings::Team::FlashNoticeComponent.new(message: "Invite sent.")
      )
      render turbo_stream: streams
    end

    def destroy
      authorize! Invite, to: :destroy?

      invite = Invite.where(tenant_id: current_tenant.id).find_by(id: params[:id])

      # Only PENDING invites are revocable. ACCEPTED invites represent completed
      # acceptance — destroying them would corrupt audit history. Treat as 404
      # (consistent with members#destroy on cross-tenant / missing-resource).
      if invite && !invite.pending?
        return render_resource_not_found
      end

      # For JSON, id-not-found aligns with members#destroy (404). For
      # turbo_stream (designer §10), preserve the idempotent remove so a stale
      # revoke click from a tab whose row already vanished doesn't flash a 404.
      if invite.nil?
        respond_to do |format|
          format.turbo_stream do
            render turbo_stream: turbo_stream.remove("team_invite_#{params[:id]}")
          end
          format.json { render json: { error: "not_found" }, status: :not_found }
          format.html { redirect_to projects_path, alert: "Not found.", status: :see_other }
          format.any  { head :not_found }
        end
        return
      end

      invite.destroy!

      streams = [ turbo_stream.remove("team_invite_#{invite.id}") ]
      # If this was the LAST pending invite, reload the empty-state component
      # so "No pending invites." reappears without a full page reload. Use
      # replace (not just remove) on the empty-state id so the placeholder
      # content is actually rendered to the user.
      if current_tenant.invites.pending.none?
        streams << turbo_stream.replace(
          "team_invites_empty",
          Settings::Team::InvitesEmptyStateComponent.new(hidden: false)
        )
      end
      render turbo_stream: streams
    end

    private

    def invite_params
      params.require(:invite).permit(:email, :role)
    end

    def render_form_with_errors(form)
      render turbo_stream: turbo_stream.replace(
        "team-invite-form",
        Settings::Team::InviteFormSectionComponent.new(form: form)
      ), status: :unprocessable_content
    end
  end
end
