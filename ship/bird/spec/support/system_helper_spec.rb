# frozen_string_literal: true

# Pins the contract for spec/support/system_helper.rb — the mixin that
# system specs include to get tenant stubbing helpers.
#
# JS errors are enforced by Cuprite's `js_errors: true` driver option
# (raises Ferrum::JavaScriptError on Runtime.exceptionThrown).
# No additional after-hook is needed or tested here.
require "rails_helper"

RSpec.describe "SystemHelper module", type: :unit do
  describe "module shape" do
    it "SystemHelper constant is defined" do
      expect(defined?(SystemHelper)).to eq("constant"),
        "SystemHelper is not defined — add spec/support/system_helper.rb and enable the autoload glob in rails_helper.rb"
    end

    it "SystemHelper is a Module" do
      expect(SystemHelper).to be_a(Module)
    end
  end

  describe "#current_tenant_id" do
    let(:helper_obj) do
      obj = Object.new
      obj.extend(SystemHelper)
      obj
    end

    it "is defined as an instance method on SystemHelper" do
      expect(SystemHelper.instance_methods).to include(:current_tenant_id)
    end

    it "returns BrainStub::DEFAULT_TENANT_ID" do
      expect(helper_obj.current_tenant_id).to eq(BrainStub::DEFAULT_TENANT_ID)
    end

    it "returns a non-nil, non-empty string" do
      # Mutation guard: catches a regression to `nil` or `""`.
      expect(helper_obj.current_tenant_id).to be_a(String)
      expect(helper_obj.current_tenant_id).not_to be_empty
    end

    it "returns a valid UUID string" do
      uuid_pattern = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
      expect(helper_obj.current_tenant_id).to match(uuid_pattern)
    end

    it "is idempotent — repeated calls on the same instance return the same frozen value" do
      first  = helper_obj.current_tenant_id
      second = helper_obj.current_tenant_id
      expect(second).to eq(first)
      expect(second).to eq(BrainStub::DEFAULT_TENANT_ID)
    end
  end

  describe "shared context registration" do
    it "the shared context 'system spec' is registered in RSpec" do
      shared_context_groups = RSpec.world.shared_example_group_registry
        .send(:shared_example_groups)[:main]
      expect(shared_context_groups).to have_key("system spec")
    end
  end
end
