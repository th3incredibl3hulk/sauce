# frozen_string_literal: true

class NotePolicy < ApplicationPolicy
  def show?
    true
  end

  def update?
    true
  end

  def destroy?
    true
  end
end
