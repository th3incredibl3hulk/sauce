# frozen_string_literal: true

class AccountPolicy < ApplicationPolicy
  # Read-only roster gate for /settings/team. Any signed-in tenant member
  # may view the team page; admin-only sections (invite form, pending
  # invites, per-row actions) are gated separately at the view layer via
  # the `admin:` kwarg and at the mutation endpoints via #invite? /
  # #remove_member? / #change_role?. sauce-x9y0.
  def view_team?
    true
  end

  # Admin pre-check used by Settings::MembersController#update and #destroy
  # (member mutation endpoints). Distinct from #view_team?: this is the
  # admin gate; #view_team? is the read-only page gate. Do NOT relax.
  def index?
    account.admin?
  end

  def invite?
    account.admin?
  end

  def remove_member?
    account.admin? && record.id != account.id
  end

  def change_role?
    account.admin? && record.id != account.id
  end

  def transfer_ownership?
    account.admin?
  end
end
