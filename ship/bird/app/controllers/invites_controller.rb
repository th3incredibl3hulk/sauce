# frozen_string_literal: true

class InvitesController < ApplicationController
  def new
    authorize! Invite, to: :create?, with: InvitePolicy
    render Invites::NewView.new(form: InviteForm.new)
  end

  def create
    authorize! Invite, to: :create?, with: InvitePolicy
    form = InviteForm.new(invite_params)
    return render_form_with_errors(form) unless form.valid?

    begin
      issued = InviteService.create_invite(
        tenant:  current_tenant,
        inviter: current_account,
        email:   form.email,
        role:    form.role
      )
    rescue ActiveRecord::RecordInvalid => e
      merge_record_errors(form, e.record)
      return render_form_with_errors(form)
    end
    apply_issued_response_headers
    render Invites::IssuedView.new(invite: issued.invite, accept_url: issued.accept_url)
  end

  def index
    authorize! Invite, to: :index?, with: InvitePolicy
    invites = Invite.pending.includes(:invited_by).order(created_at: :desc)
    render Invites::IndexView.new(invites: invites)
  end

  private

  def invite_params
    params.require(:invite).permit(:email, :role)
  end

  def render_form_with_errors(form)
    render Invites::NewView.new(form: form), status: :unprocessable_content
  end

  # Copy model-level validation errors back onto the form so the re-render
  # surfaces them (form has its own ActiveModel::Errors). Merges :email and
  # :role — the only fields the form exposes to the user.
  def merge_record_errors(form, record)
    record.errors[:email].each { |msg| form.errors.add(:email, msg) }
    record.errors[:role].each  { |msg| form.errors.add(:role, msg) }
  end

  def apply_issued_response_headers
    response.headers["Cache-Control"] = "no-store, no-cache, must-revalidate, private"
    response.headers["Pragma"] = "no-cache"
    response.headers["Referrer-Policy"] = "no-referrer"
  end
end
