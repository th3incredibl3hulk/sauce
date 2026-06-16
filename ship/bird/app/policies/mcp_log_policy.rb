# frozen_string_literal: true

class McpLogPolicy < ApplicationPolicy
  def index?
    true
  end

  def show?
    true
  end
end
