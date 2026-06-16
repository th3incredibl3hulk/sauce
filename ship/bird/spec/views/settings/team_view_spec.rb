# frozen_string_literal: true

require "rails_helper"

# Settings::TeamView — top-level Phlex view for /settings/team.
#
# Covers:
#   - D2: `viewer_is_admin:` kwarg is required. Omitting it raises ArgumentError
#     at instantiation time, making future call-site omissions a CI failure
#     rather than a silent UI regression.
#   - viewer_is_admin: true renders invite form, pending invites section, and
#     per-row action triggers.
#   - viewer_is_admin: false hides admin-only sections and per-row triggers.
#
# The rename `admin:` → `viewer_is_admin:` is the safety-net for production
# GREEN — these specs pass `viewer_is_admin:` so they will FAIL until the
# view's #initialize is updated to accept that kwarg.
RSpec.describe "Settings::TeamView", type: :unit do
  include FinchTenantSetup

  let(:tenant) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

  # Use distinct integer IDs rather than SecureRandom.uuid: the accounts table
  # uses a bigint PK, so Rails casts UUID strings to Integer via leading-digit
  # extraction ("9a..." → 9, "ab..." → 0). See member_row_component_spec for
  # the full explanation.
  let(:current_account) do
    a = Account.new(email: "admin@finch.local", role: :admin)
    a.id = 1
    a
  end

  let(:member_account) do
    m = Account.new(email: "member@finch.local", role: :member)
    m.id = 2
    m
  end

  def render_view(**kwargs)
    view = Settings::TeamView.new(**kwargs)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    view.render_in(controller.view_context)
  end

  # -----------------------------------------------------------------------
  # D2 — required kwarg: viewer_is_admin
  # -----------------------------------------------------------------------
  describe "viewer_is_admin: kwarg is required (D2)" do
    it "raises ArgumentError when viewer_is_admin: is omitted" do
      expect {
        Settings::TeamView.new(
          current_account: current_account,
          members:         [],
          pending_invites: []
          # viewer_is_admin: intentionally omitted
        )
      }.to raise_error(ArgumentError, /viewer_is_admin/)
    end

    it "raises ArgumentError when the old admin: kwarg is passed instead of viewer_is_admin:" do
      # After the rename, the old keyword must no longer be accepted.
      expect {
        Settings::TeamView.new(
          current_account: current_account,
          members:         [],
          pending_invites: [],
          admin:           true
        )
      }.to raise_error(ArgumentError, /unknown keyword: :admin|missing keyword: :viewer_is_admin/)
    end
  end

  # -----------------------------------------------------------------------
  # viewer_is_admin: true — admin-only sections rendered
  # -----------------------------------------------------------------------
  describe "when viewer_is_admin: true" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_view(
          current_account: current_account,
          members:         [ member_account ],
          pending_invites: [],
          viewer_is_admin: true
        )
      )
    end

    it "renders the 'Invite a teammate' section heading" do
      expect(doc).to have_text("Invite a teammate")
    end

    it "renders the 'Pending invites' section heading" do
      expect(doc).to have_text("Pending invites")
    end

    it "renders the member-actions-trigger for member rows" do
      expect(doc).to have_css('[data-test-id="member-actions-trigger"]', visible: :all)
    end
  end

  # -----------------------------------------------------------------------
  # viewer_is_admin: false — admin-only sections hidden
  # -----------------------------------------------------------------------
  describe "when viewer_is_admin: false" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_view(
          current_account: current_account,
          members:         [ member_account ],
          pending_invites: [],
          viewer_is_admin: false
        )
      )
    end

    it "does NOT render the 'Invite a teammate' section" do
      expect(doc).to have_no_text("Invite a teammate")
    end

    it "does NOT render the 'Pending invites' section" do
      expect(doc).to have_no_text("Pending invites")
    end

    it "does NOT render any member-actions-trigger" do
      expect(doc).to have_no_css('[data-test-id="member-actions-trigger"]', visible: :all)
    end
  end

  # -----------------------------------------------------------------------
  # Page chrome always present regardless of viewer_is_admin
  # -----------------------------------------------------------------------
  describe "invariant page chrome" do
    subject(:doc) do
      Capybara::Node::Simple.new(
        render_view(
          current_account: current_account,
          members:         [ member_account ],
          pending_invites: [],
          viewer_is_admin: false
        )
      )
    end

    it "renders the 'Team' heading" do
      expect(doc).to have_text("Team")
    end

    it "renders the member email in the roster" do
      expect(doc).to have_text("member@finch.local")
    end
  end
end
