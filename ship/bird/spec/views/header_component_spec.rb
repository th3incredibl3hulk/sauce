# frozen_string_literal: true

require "rails_helper"

# HeaderComponent Phlex view spec.
#
# Authenticated mode: shows the email as a user-menu trigger; Sign out (POST /logout)
# and Settings live inside the dropdown panel with CSRF preserved on the form.
# Anonymous mode (account: nil): shows a "Sign in" link to /login.
RSpec.describe "HeaderComponent", type: :unit do
  def render_component(account:, tenant: nil)
    component = HeaderComponent.new(account: account, tenant: tenant)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    vc = controller.view_context
    component.render_in(vc)
  end

  context "when an account is logged in" do
    # Account is acts_as_tenant-scoped; with require_tenant=true the bare
    # `Account.new` raises NoTenantSet. FinchTenantSetup wraps each example
    # in `ActsAsTenant.with_tenant(finch)` so the constructor runs cleanly.
    include FinchTenantSetup

    subject(:doc) { Capybara::Node::Simple.new(render_component(account: account, tenant: finch)) }

    let(:finch) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
    let(:account) do
      a = Account.new(email: "operator@finch.local", role: :admin)
      a.id = 42
      a
    end

    it "renders the account email inside a [data-testid=account-email] hook" do
      expect(doc).to have_css('[data-testid="account-email"]', text: "operator@finch.local")
    end

    it "renders the tenant name inside a [data-testid=tenant-name] hook" do
      expect(doc).to have_css('[data-testid="tenant-name"]', text: finch.name)
    end

    it "exposes the tenant name as the title attribute for hover on truncation" do
      expect(doc.find('[data-testid="tenant-name"]')["title"]).to eq(finch.name)
    end

    it "labels the tenant-name span with an a11y workspace prefix" do
      expect(doc.find('[data-testid="tenant-name"]')["aria-label"]).to eq("Active workspace: #{finch.name}")
    end

    it "renders a logout form posting to /logout" do
      expect(doc).to have_css('form[action="/logout"][method="post"]')
    end

    it "the logout form includes a CSRF authenticity_token input" do
      form = doc.find('form[action="/logout"]')
      expect(form).to have_css('input[type="hidden"][name="authenticity_token"]', visible: :all)
    end

    it "the logout form has a submit button labeled Sign out" do
      expect(doc).to have_css('form[action="/logout"] button[type="submit"]', text: /sign out/i)
    end

    # mutation-guard: catches a regression where the logout form is rendered
    # without `data-turbo="false"`. Phlex's `data: { turbo: false }` silently
    # drops the attribute under HTML5 boolean semantics, so the value MUST be
    # the string "false". When the application layout loads Turbo, Turbo
    # would otherwise intercept the submission and break the rodauth logout
    # redirect chain.
    it "the logout form opts out of Turbo via data-turbo='false'" do
      form = doc.find('form[action="/logout"]')
      expect(form["data-turbo"]).to eq("false")
    end

    it "does NOT render a 'Sign in' link" do
      expect(doc).not_to have_css('a[href="/login"]')
    end
  end

  context "when an account is logged in but tenant is nil" do
    include FinchTenantSetup

    subject(:doc) { Capybara::Node::Simple.new(render_component(account: account, tenant: nil)) }

    let(:account) do
      a = Account.new(email: "operator@finch.local")
      a.id = 42
      a
    end

    it "renders the account email" do
      expect(doc).to have_css('[data-testid="account-email"]', text: "operator@finch.local")
    end

    it "does NOT render a tenant-name node" do
      expect(doc).not_to have_css('[data-testid="tenant-name"]')
    end

    it "still renders the user-menu trigger when tenant is nil" do
      expect(doc).to have_css('[data-testid="user-menu-trigger"]', visible: :all)
    end

    it "still renders the user-menu panel when tenant is nil" do
      expect(doc).to have_css('[data-testid="user-menu-panel"]', visible: :all)
    end

    it "menu header row in panel shows account email but omits the user-menu-tenant line when tenant is nil" do
      panel = doc.find('[data-testid="user-menu-panel"]', visible: :all)
      header_row = panel.find('[role="presentation"]', visible: :all)
      expect(header_row).to have_text("operator@finch.local")
      # MENU_HEADER_2 block (tenant name line) is guarded by `if @tenant` in header_component.rb
      # and tagged with data-testid="user-menu-tenant" so absence is testable without counting siblings.
      expect(header_row).not_to have_css('[data-testid="user-menu-tenant"]', visible: :all)
    end
  end

  # Admin-only Settings link → /settings/invites. Renders for admin
  # accounts only; member accounts must not see it. data-testid is the
  # stable hook for both tests and future Stimulus enhancement.
  context "when rendering the Settings link" do
    include FinchTenantSetup

    subject(:doc) { Capybara::Node::Simple.new(render_component(account: account)) }

    context "when account is admin" do
      let(:account) do
        a = Account.new(email: "admin@finch.local", role: :admin)
        a.id = 42
        a
      end

      it "renders a [data-testid=settings-link] anchor pointing at /settings" do
        expect(doc).to have_css('a[data-testid="settings-link"][href="/settings"]')
      end
    end

    context "when account is member" do
      let(:account) do
        a = Account.new(email: "member@finch.local", role: :member)
        a.id = 43
        a
      end

      it "renders [data-testid=settings-link] pointing at /settings (non-admin can self-serve password change)" do
        expect(doc).to have_css('a[data-testid="settings-link"][href="/settings"]')
      end
    end
  end

  context "when an admin account is logged in with a tenant (combined render)" do
    include FinchTenantSetup

    subject(:doc) { Capybara::Node::Simple.new(render_component(account: account, tenant: finch)) }

    let(:finch) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }
    let(:account) do
      a = Account.new(email: "admin@finch.local", role: :admin)
      a.id = 42
      a
    end

    it "renders the Settings link, account email, and tenant name together" do
      expect(doc).to have_css('a[data-testid="settings-link"][href="/settings"]')
      expect(doc).to have_css('[data-testid="account-email"]', text: "admin@finch.local")
      expect(doc).to have_css('[data-testid="tenant-name"]', text: finch.name)
    end
  end

  # ── User-menu ARIA markup (server-rendered initial state) ──────────────────
  # These examples lock down the static HTML produced by HeaderComponent.
  # JS-driven state changes (aria-expanded="true", panel visible) belong in
  # the system spec; the view spec only sees the server-rendered snapshot.
  context "when inspecting user menu markup" do
    include FinchTenantSetup

    let(:finch) { Tenant.find_by!(slug: Tenant::FINCH_SLUG) }

    context "when account is admin" do
      subject(:doc) { Capybara::Node::Simple.new(render_component(account: account, tenant: finch)) }

      let(:account) do
        a = Account.new(email: "admin@finch.local", role: :admin)
        a.id = 42
        a
      end

      it "wrapper [data-testid=user-menu] carries data-controller=user-menu" do
        node = doc.find('[data-testid="user-menu"]')
        expect(node["data-controller"]).to eq("user-menu")
      end

      it "wrapper carries declarative data-action for window keydown and click (Esc + outside-click wiring)" do
        node = doc.find('[data-testid="user-menu"]')
        action = node["data-action"]
        expect(action).to include("keydown@window->user-menu#closeOnEscape")
        expect(action).to include("click@window->user-menu#closeOnOutsideClick")
      end

      it "trigger is a <button type=button> with aria-haspopup=menu" do
        node = doc.find('[data-testid="user-menu-trigger"]')
        expect(node.tag_name).to eq("button")
        expect(node["type"]).to eq("button")
        expect(node["aria-haspopup"]).to eq("menu")
      end

      it "trigger has initial aria-expanded=false" do
        node = doc.find('[data-testid="user-menu-trigger"]')
        expect(node["aria-expanded"]).to eq("false")
      end

      it "trigger has aria-controls=user-menu-panel and id=user-menu-trigger" do
        node = doc.find('[data-testid="user-menu-trigger"]')
        expect(node["aria-controls"]).to eq("user-menu-panel")
        expect(node["id"]).to eq("user-menu-trigger")
      end

      it "panel [data-testid=user-menu-panel] has role=menu" do
        node = doc.find('[data-testid="user-menu-panel"]')
        expect(node["role"]).to eq("menu")
      end

      it "panel carries the hidden class on initial render (closed by default)" do
        node = doc.find('[data-testid="user-menu-panel"]', visible: :all)
        expect(node["class"].split(/\s+/)).to include("hidden")
      end

      it "panel has aria-labelledby=user-menu-trigger and id=user-menu-panel" do
        node = doc.find('[data-testid="user-menu-panel"]', visible: :all)
        expect(node["aria-labelledby"]).to eq("user-menu-trigger")
        expect(node["id"]).to eq("user-menu-panel")
      end

      it "settings-link carries role=menuitem" do
        node = doc.find('[data-testid="settings-link"]', visible: :all)
        expect(node["role"]).to eq("menuitem")
      end

      it "sign-out button inside logout form carries role=menuitem" do
        node = doc.find('form[action="/logout"] button[type="submit"]', visible: :all)
        expect(node["role"]).to eq("menuitem")
      end

      it "panel header row uses role=presentation and contains full email + tenant name" do
        panel = doc.find('[data-testid="user-menu-panel"]', visible: :all)
        header_row = panel.find('[role="presentation"]', visible: :all)
        expect(header_row).to have_text("admin@finch.local")
        expect(header_row).to have_text(finch.name)
      end

      it "role=separator is present between header row and first menuitem (admin has Settings)" do
        panel = doc.find('[data-testid="user-menu-panel"]', visible: :all)
        expect(panel).to have_css('[role="separator"]', visible: :all)
      end

      it "caret element has aria-hidden=true" do
        # The caret is inside the trigger; locate it by aria-hidden attribute.
        trigger = doc.find('[data-testid="user-menu-trigger"]')
        caret = trigger.find('[aria-hidden="true"]', visible: :all)
        expect(caret["aria-hidden"]).to eq("true")
      end

      it "emits exact static IDs with aria-controls/aria-labelledby in sync (documents the single-instance constraint)" do
        # If a future PR per-instance-randomizes the IDs to allow multi-mount, the eq() checks
        # fail loud and the aria-roundtrip below catches any drift between the two attributes
        # and the actual element IDs.
        trigger = doc.find('[data-testid="user-menu-trigger"]', visible: :all)
        panel   = doc.find('[data-testid="user-menu-panel"]', visible: :all)
        expect(trigger["id"]).to eq("user-menu-trigger")
        expect(panel["id"]).to eq("user-menu-panel")
        expect(trigger["aria-controls"]).to eq(panel["id"])
        expect(panel["aria-labelledby"]).to eq(trigger["id"])
      end

      it "logout form carries data-action wiring it to user-menu#disableOnSubmit (markup-level double-submit guard)" do
        form = doc.find('form[action="/logout"]', visible: :all)
        expect(form["data-action"]).to include("submit->user-menu#disableOnSubmit")
      end
    end

    context "when account is member (non-admin)" do
      subject(:doc) { Capybara::Node::Simple.new(render_component(account: account, tenant: finch)) }

      let(:account) do
        a = Account.new(email: "member@finch.local", role: :member)
        a.id = 43
        a
      end

      it "role=separator is present between header row and Settings (member sees Settings too)" do
        panel = doc.find('[data-testid="user-menu-panel"]', visible: :all)
        expect(panel).to have_css('[role="separator"]', visible: :all)
      end

      it "sign-out button still carries role=menuitem" do
        node = doc.find('form[action="/logout"] button[type="submit"]', visible: :all)
        expect(node["role"]).to eq("menuitem")
      end
    end
  end

  context "when account is nil (anonymous)" do
    subject(:doc) { Capybara::Node::Simple.new(render_component(account: nil)) }

    it "renders a 'Sign in' link to /login" do
      expect(doc).to have_css('a[href="/login"]', text: /sign in/i)
    end

    it "does NOT render a logout form" do
      expect(doc).not_to have_css('form[action="/logout"]')
    end

    it "does NOT render an [data-testid=account-email] node" do
      expect(doc).not_to have_css('[data-testid="account-email"]')
    end

    it "does NOT render a tenant-name node" do
      expect(doc).not_to have_css('[data-testid="tenant-name"]')
    end
  end
end
