# frozen_string_literal: true

class InvitePolicy < ApplicationPolicy
  def create?
    account.admin?
  end

  def show?
    account.admin?
  end

  def index?
    account.admin?
  end

  def destroy?
    account.admin?
  end
end
