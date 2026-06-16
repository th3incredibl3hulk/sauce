# frozen_string_literal: true

require "rails_helper"

# Settings::Team::MemberRowComponent — per-row component in the team roster.
#
# Covers:
#   - D2: `viewer_is_admin:` kwarg is required. Omitting it raises ArgumentError
#     at instantiation time, making future call-site omissions a CI failure
#     rather than a silent UI regression.
#   - viewer_is_admin: true renders the ⋯ dropdown trigger (member-actions-trigger).
#   - viewer_is_admin: false omits the trigger entirely.
#
# The rename `admin:` → `viewer_is_admin:` is the safety-net for production
# GREEN — these specs pass `viewer_is_admin:` so they will FAIL until the
# component's #initialize is updated to accept that kwarg.
RSpec.describe "Settings::Team::MemberRowComponent", type: :unit do
  include FinchTenantSetup

  let(:tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

  # Use distinct integer IDs rather than SecureRandom.uuid: the accounts table
  # uses a bigint PK, so Rails casts UUID strings to Integer via leading-digit
  # extraction ("9a..." → 9, "ab..." → 0). Two UUIDs starting with non-digit
  # hex chars both cast to 0, making self_target? return true and disabling
  # the Remove member button — causing `have_button("Remove member")` to fail
  # intermittently (~14% probability per pair).
  let(:account) do
    a = Account.new(email: "member@finch.local", role: :member)
    a.id = 1
    a
  end

  let(:current_account) do
    c = Account.new(email: "admin@finch.local", role: :admin)
    c.id = 2
    c
  end

  def render_component(**kwargs)
    component = Settings::Team::MemberRowComponent.new(**kwargs)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    component.render_in(controller.view_context)
  end

  # -----------------------------------------------------------------------
  # D2 — required kwarg: viewer_is_admin
  # -----------------------------------------------------------------------
  describe "viewer_is_admin: kwarg is required (D2)" do
    it "raises ArgumentError when viewer_is_admin: is omitted" do
      expect {
        Settings::Team::MemberRowComponent.new(
          account:         account,
          current_account: current_account
          # viewer_is_admin: intentionally omitted
        )
      }.to raise_error(ArgumentError, /viewer_is_admin/)
    end

    it "raises ArgumentError when the old admin: kwarg is passed instead of viewer_is_admin:" do
      # After the rename, the old keyword must no longer be accepted.
      expect {
        Settings::Team::MemberRowComponent.new(
          account:         account,
          current_account: current_account,
          admin:           true
        )
      }.to raise_error(ArgumentError, /unknown keyword: :admin|missing keyword: :viewer_is_admin/)
    end
  end

  # -----------------------------------------------------------------------
  # viewer_is_admin: true — actions dropdown is rendered
  # -----------------------------------------------------------------------
  describe "when viewer_is_admin: true" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_component(
          account:          account,
          current_account:  current_account,
          viewer_is_admin:  true
        )
      )
    end

    it "renders the member-actions-trigger (⋯ dropdown button)" do
      expect(doc).to have_css('[data-test-id="member-actions-trigger"]', visible: :all)
    end

    it "renders the Remove member button inside the dropdown menu" do
      expect(doc).to have_button("Remove member", visible: :all)
    end
  end

  # -----------------------------------------------------------------------
  # viewer_is_admin: false — actions dropdown is NOT rendered
  # -----------------------------------------------------------------------
  describe "when viewer_is_admin: false" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_component(
          account:          account,
          current_account:  current_account,
          viewer_is_admin:  false
        )
      )
    end

    it "does NOT render the member-actions-trigger" do
      expect(doc).to have_no_css('[data-test-id="member-actions-trigger"]', visible: :all)
    end

    it "does NOT render a Remove member button" do
      expect(doc).to have_no_button("Remove member", visible: :all)
    end
  end

  # -----------------------------------------------------------------------
  # email and role label are always present regardless of viewer_is_admin
  # -----------------------------------------------------------------------
  describe "row identity always visible" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_component(
          account:          account,
          current_account:  current_account,
          viewer_is_admin:  false
        )
      )
    end

    it "renders the account email" do
      expect(doc).to have_text("member@finch.local")
    end

    it "renders the role label" do
      expect(doc).to have_text(/member/i)
    end
  end
end
