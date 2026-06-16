# frozen_string_literal: true

# ApplicationPolicy spec — tests the ensure_tenant_match pre_check in isolation
# using a minimal stub subclass so we don't depend on any concrete policy.
require "rails_helper"

RSpec.describe ApplicationPolicy, type: :policy do
  include FinchTenantSetup

  # Stub subclass that declares a single rule so we have something to call.
  # Policy specs test the pre_check by exercising a rule: if ensure_tenant_match
  # denies, the rule is never reached. We define :read? as always-true so any
  # denial we see must come from the pre_check.
  let(:stub_policy_class) do
    Class.new(ApplicationPolicy) do
      def read?
        true
      end
    end
  end

  let(:tenant_id)       { SecureRandom.uuid }
  let(:foreign_tenant_id) { SecureRandom.uuid }

  # An actor whose tenant_id matches the record.
  let(:actor) do
    ActsAsTenant.without_tenant do
      tenant = Tenant.find_or_create_by!(slug: Tenant::FINCH_SLUG) { |t| t.name = "Finch" }
      build(:account, tenant: tenant, role: :member)
    end
  end

  # A record that has a tenant_id matching the actor.
  let(:same_tenant_record) do
    instance_double(BrainResource::Note, tenant_id: actor.tenant_id)
  end

  # A record that has a different tenant_id.
  let(:foreign_record) do
    instance_double(BrainResource::Note, tenant_id: foreign_tenant_id)
  end

  # A record that does NOT respond_to?(:tenant_id) — pre_check must pass through.
  let(:record_without_tenant_id) do
    instance_double(BrainResource::Note)
  end

  # A record with a blank (nil) tenant_id — pre_check must pass through.
  let(:record_with_nil_tenant_id) do
    instance_double(BrainResource::Note, tenant_id: nil)
  end

  describe "#ensure_tenant_match pre_check (via read?)" do
    context "when record.tenant_id matches actor.tenant_id (same tenant)" do
      it "allows the rule to proceed (returns true)" do
        policy = stub_policy_class.new(same_tenant_record, account: actor)
        expect(policy).to be_allowed_to(:read?)
      end
    end

    context "when record.tenant_id does NOT match actor.tenant_id (cross-tenant)" do
      it "denies access before the rule is evaluated" do
        policy = stub_policy_class.new(foreign_record, account: actor)
        expect(policy).not_to be_allowed_to(:read?)
      end
    end

    context "when record does not respond to tenant_id" do
      it "passes through and allows the rule to proceed" do
        allow(record_without_tenant_id).to receive(:respond_to?).with(:tenant_id).and_return(false)
        policy = stub_policy_class.new(record_without_tenant_id, account: actor)
        expect(policy).to be_allowed_to(:read?)
      end
    end

    # -------------------------------------------------------------------------
    # C6-NilTenantIdDeny — an INSTANCE record that responds to :tenant_id but
    # has nil or blank value is a suspicious Brain payload (missing field).
    # The pre_check denies rather than silently passing through.
    # -------------------------------------------------------------------------

    context "when instance record has tenant_id = nil (Brain payload missing field)" do
      # Uses a plain Struct instance so respond_to?(:tenant_id) is naturally
      # true without needing instance_double + receive(:respond_to?) stubs.
      let(:nil_tenant_instance) do
        Struct.new(:tenant_id).new(nil)
      end

      it "denies access — nil tenant_id on an instance is not a class-level authorize" do
        policy = stub_policy_class.new(nil_tenant_instance, account: actor)
        expect(policy).not_to be_allowed_to(:read?)
      end
    end

    context "when instance record has tenant_id = '' (Brain payload empty string)" do
      let(:blank_tenant_instance) do
        Struct.new(:tenant_id).new("")
      end

      it "denies access — empty-string tenant_id on an instance must not bypass the check" do
        policy = stub_policy_class.new(blank_tenant_instance, account: actor)
        expect(policy).not_to be_allowed_to(:read?)
      end
    end

    context "when subject is a Class (class-level authorize, no tenant_id instance method)" do
      # BrainResource::Note is a Struct class. Struct classes do NOT expose
      # member accessors on the class object — BrainResource::Note.respond_to?(:tenant_id)
      # is false. This covers the class-level authorize case (e.g. index?, create?)
      # and must remain allowed after the nil-guard fix lands.
      it "still allows access when the subject is a Class (regression guard)" do
        policy = stub_policy_class.new(BrainResource::Note, account: actor)
        expect(policy).to be_allowed_to(:read?)
      end
    end

    # -------------------------------------------------------------------------
    # End C6 specs
    # -------------------------------------------------------------------------

    context "when tenant_ids match but differ only in UUID case" do
      it "allows access (UUIDs are case-insensitive per RFC 4122)" do
        upcased_record = instance_double(BrainResource::Note, tenant_id: actor.tenant_id.to_s.upcase)
        policy = stub_policy_class.new(upcased_record, account: actor)
        expect(policy).to be_allowed_to(:read?)
      end
    end

    context "when record has an uppercase-UUID tenant_id that is a FOREIGN tenant" do
      it "still denies cross-tenant access regardless of UUID case" do
        # Guards against a mutation that removes .downcase and relies on
        # structural equality — a foreign UUID in uppercase must still be denied.
        uppercase_foreign_record = instance_double(
          BrainResource::Note,
          tenant_id: foreign_tenant_id.upcase
        )
        policy = stub_policy_class.new(uppercase_foreign_record, account: actor)
        expect(policy).not_to be_allowed_to(:read?)
      end
    end
  end
end
