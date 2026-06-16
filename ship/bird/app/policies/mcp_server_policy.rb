# frozen_string_literal: true

class McpServerPolicy < ApplicationPolicy
  def show?
    true
  end

  def update?
    true
  end
end
