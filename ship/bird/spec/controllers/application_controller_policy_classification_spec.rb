# frozen_string_literal: true

# policy_classification_spec.rb — pins the post-fix invariant for
# cross_tenant_failure? policy classification (C5-AllowlistInversion).
#
# The correct invariant is:
#   1. Every ApplicationPolicy descendant is explicitly classified in one of
#      two constants: RESOURCE_POLICIES or ROLE_GATED_POLICIES.
#   2. cross_tenant_failure? returns true ONLY for known resource policies.
#      An unknown policy class must default to 403 (role denial), NOT 404.
require "rails_helper"

RSpec.describe ApplicationController, type: :controller do
  include FinchTenantSetup

  let(:tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

  # ──────────────────────────────────────────────────────────────────────────
  # Spec 1 — CI-style classification completeness
  # Every ApplicationPolicy descendant must appear in exactly one of two
  # classification constants on ApplicationController.
  # ──────────────────────────────────────────────────────────────────────────
  describe "policy classification registry" do
    describe "ApplicationController::RESOURCE_POLICIES" do
      it "is defined as a constant on ApplicationController" do
        expect(described_class.const_defined?(:RESOURCE_POLICIES)).to be(true),
          "ApplicationController::RESOURCE_POLICIES is not defined. " \
          "GREEN must add this constant listing all resource policy classes."
      end

      it "is an Array" do
        expect(ApplicationController::RESOURCE_POLICIES).to be_an(Array)
      end

      it "contains only Class objects that are ApplicationPolicy descendants" do
        ApplicationController::RESOURCE_POLICIES.each do |klass|
          expect(klass).to be_a(Class),
            "Expected #{klass.inspect} to be a Class"
          expect(klass.ancestors).to include(ApplicationPolicy),
            "Expected #{klass.name} to be a descendant of ApplicationPolicy"
        end
      end
    end

    describe "ApplicationController::ROLE_GATED_POLICIES" do
      it "is defined as a constant on ApplicationController" do
        expect(described_class.const_defined?(:ROLE_GATED_POLICIES)).to be(true),
          "ApplicationController::ROLE_GATED_POLICIES is not defined. " \
          "GREEN must add this constant listing all role-gated policy classes."
      end

      it "is an Array" do
        expect(ApplicationController::ROLE_GATED_POLICIES).to be_an(Array)
      end

      it "contains only Class objects that are ApplicationPolicy descendants" do
        ApplicationController::ROLE_GATED_POLICIES.each do |klass|
          expect(klass).to be_a(Class),
            "Expected #{klass.inspect} to be a Class"
          expect(klass.ancestors).to include(ApplicationPolicy),
            "Expected #{klass.name} to be a descendant of ApplicationPolicy"
        end
      end
    end

    describe "union coverage" do
      # Force eager-load all policy constants so ApplicationPolicy.descendants
      # is fully populated in the test environment.
      before(:all) do # rubocop:disable RSpec/BeforeAfterAll
        Rails.application.eager_load! unless Rails.application.config.eager_load
      end

      it "RESOURCE_POLICIES and ROLE_GATED_POLICIES together cover every ApplicationPolicy descendant exactly once" do
        # Guard: both constants must exist before asserting coverage.
        unless described_class.const_defined?(:RESOURCE_POLICIES) &&
               described_class.const_defined?(:ROLE_GATED_POLICIES)
          skip "Constants not yet defined — prerequisite spec already failing"
        end

        all_classified = ApplicationController::RESOURCE_POLICIES +
                         ApplicationController::ROLE_GATED_POLICIES

        # Filter to currently-defined named policy classes only. Anonymous
        # classes (name == nil) are filtered first. `stub_const` test stubs
        # (e.g., UnknownStubPolicy at L145) keep their Class object — and its
        # cached .name — in ApplicationPolicy.descendants after the stubbed
        # constant is rolled back; checking `Object.const_defined?(c.name)`
        # excludes those leaked classes because the constant no longer exists.
        # Belongs in the spec, not production, because it's defending against
        # a test-only leak pattern.
        all_descendants = ApplicationPolicy.descendants.select do |c|
          c.name && Object.const_defined?(c.name)
        end

        unclassified = all_descendants - all_classified
        expect(unclassified).to be_empty,
          "The following ApplicationPolicy descendants are not classified in " \
          "RESOURCE_POLICIES or ROLE_GATED_POLICIES: #{unclassified.map(&:name).join(', ')}. " \
          "Add them to the appropriate constant in ApplicationController."
      end

      it "RESOURCE_POLICIES and ROLE_GATED_POLICIES are disjoint (no policy in both)" do
        unless described_class.const_defined?(:RESOURCE_POLICIES) &&
               described_class.const_defined?(:ROLE_GATED_POLICIES)
          skip "Constants not yet defined — prerequisite spec already failing"
        end

        overlap = ApplicationController::RESOURCE_POLICIES &
                  ApplicationController::ROLE_GATED_POLICIES
        expect(overlap).to be_empty,
          "These policies appear in both constants: #{overlap.map(&:name).join(', ')}. " \
          "Each policy must be in exactly one classification list."
      end
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Spec 2 — Unknown policy class defaults to 403 (not 404)
  #
  # Wire the anonymous controller to call authorize! with UnknownStubPolicy —
  # which always denies. Assert the response is the 403 path (render_forbidden),
  # NOT the 404 path (render_resource_not_found).
  # ──────────────────────────────────────────────────────────────────────────
  context "when ActionPolicy::Unauthorized is raised by an unknown (unclassified) policy" do
    let(:member) do
      ActsAsTenant.with_tenant(tenant) do
        Account.create!(
          email: "unknown-policy-#{SecureRandom.hex(4)}@finch.local",
          status: :verified
        ).tap { |a| a.set_password("twelve-chars-min") }.tap(&:save!)
      end
    end

    controller(described_class) do
      skip_before_action :require_browser_account, raise: false

      def index
        # UnknownStubPolicy is not in RESOURCE_POLICIES — denial routes to 403.
        # The record's tenant_id matches the actor so ensure_tenant_match passes;
        # the deny! in show? is the source of the Unauthorized raise.
        record = Struct.new(:tenant_id).new(current_account.tenant_id)
        authorize! record, to: :show?, with: UnknownStubPolicy
        render plain: "ok"
      end
    end

    before do
      # stub_const scopes UnknownStubPolicy to this example group only, so it
      # does not permanently pollute ApplicationPolicy.descendants. The constant
      # is resolved at request time (inside the index action), not at class-load
      # time, so stub_const in before works correctly.
      stub_const("UnknownStubPolicy", Class.new(ApplicationPolicy) do
        def show?
          deny!
        end
      end)
      routes.draw { get "index" => "anonymous#index" }
      allow_any_instance_of(described_class) # rubocop:disable RSpec/AnyInstance
        .to receive(:current_account).and_return(member)
      get :index
    end

    it "responds with a redirect (not 200 or 500)" do
      # Both render_forbidden and render_resource_not_found redirect for HTML —
      # this assertion guards against the rescue_from not firing at all.
      expect(response).to have_http_status(:redirect)
    end

    it "sets the 'You don't have permission' flash — not the 'Not found.' flash" do
      expect(flash[:alert]).to eq("You don't have permission to do that."),
        "Expected 403 flash ('You don't have permission to do that.') but got: #{flash[:alert].inspect}. " \
        "Unknown policy classes must default to 403, not 404."
    end

    it "does NOT set a 'Not found.' flash for an unknown policy class" do
      expect(flash[:alert]).not_to eq("Not found."),
        "Unknown policy class produced a 404 flash — the predicate defaulted to cross-tenant denial " \
        "instead of role denial. cross_tenant_failure? must return false for unclassified policies."
    end

    it "redirects to projects_path (consistent with render_forbidden, not render_resource_not_found)" do
      expect(response).to redirect_to(projects_path)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Spec 3 — Regression: same-tenant role denial → 403
  # ──────────────────────────────────────────────────────────────────────────
  context "when same-tenant role denial occurs (regression guard)" do
    let(:member) do
      ActsAsTenant.with_tenant(tenant) do
        Account.create!(
          email: "regression-role-#{SecureRandom.hex(4)}@finch.local",
          status: :verified
        ).tap { |a| a.set_password("twelve-chars-min") }.tap(&:save!)
      end
    end
    let(:target) do
      ActsAsTenant.with_tenant(tenant) do
        Account.create!(
          email: "regression-target-#{SecureRandom.hex(4)}@finch.local",
          status: :verified
        ).tap { |a| a.set_password("twelve-chars-min") }.tap(&:save!)
      end
    end

    controller(described_class) do
      skip_before_action :require_browser_account, raise: false

      def index
        target = Account.find_by(email: params[:target_email])
        authorize! target, to: :invite?, with: AccountPolicy
        render plain: "ok"
      end
    end

    before do
      routes.draw { get "index" => "anonymous#index" }
      allow_any_instance_of(described_class) # rubocop:disable RSpec/AnyInstance
        .to receive(:current_account).and_return(member)
      get :index, params: { target_email: target.email }
    end

    it "redirects (not 200)" do
      expect(response).to have_http_status(:redirect)
    end

    it "sets 'You don't have permission to do that.' flash — not 'Not found.'" do
      expect(flash[:alert]).to eq("You don't have permission to do that.")
    end

    it "redirects to projects_path" do
      expect(response).to redirect_to(projects_path)
    end
  end
end
