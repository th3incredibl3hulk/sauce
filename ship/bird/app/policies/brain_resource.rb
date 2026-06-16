# frozen_string_literal: true

# BrainResource — lightweight value objects that wrap Brain JSON payloads
# so the action_policy pre_check can compare tenant_id fields.
#
# Each struct declares `policy_class` so action_policy resolves the correct
# top-level policy without looking for BrainResource::NotePolicy, etc.
module BrainResource
  # Creates a keyword-init Struct with a `policy_class` class method.
  def self.define(policy_class, *fields)
    Struct.new(*fields, keyword_init: true).tap do |klass|
      klass.define_singleton_method(:policy_class) { policy_class }
    end
  end

  Note           = define(::NotePolicy,           :id, :tenant_id, :project_id)
  Project        = define(::ProjectPolicy,        :id, :tenant_id)
  McpServer      = define(::McpServerPolicy,      :id, :tenant_id, :project_id)
  McpLog         = define(::McpLogPolicy,         :id, :tenant_id, :project_id)
end
