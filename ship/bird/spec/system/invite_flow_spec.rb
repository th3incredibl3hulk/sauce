# frozen_string_literal: true

require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Invite flow (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  RSpec.describe "Invite flow", type: :system do
    include BrainStub
    include FinchTenantSetup

    let(:admin_email)     { "admin-invite-test@finch.local" }
    let(:admin_password)  { "admin-password-invite" }
    let(:member_email)    { "member-invite-test@finch.local" }
    let(:member_password) { "member-password-invite" }

    def submit_invite_form
      click_button "Send invite"
    end

    def create_admin(email: admin_email, password: admin_password)
      tenant = Tenant.find_by!(slug: Tenant::FINCH_SLUG)
      ActsAsTenant.without_tenant do
        Account.find_or_create_by!(email: email, tenant_id: tenant.id) do |a|
          a.status = :verified
          a.role   = :admin
          a.tenant = tenant
          a.set_password(password)
        end.tap { |a| a.update_columns(status: Account.statuses[:verified], role: Account.roles[:admin]) }
      end
    end

    def create_member(email: member_email, password: member_password)
      tenant = Tenant.find_by!(slug: Tenant::FINCH_SLUG)
      ActsAsTenant.without_tenant do
        Account.find_or_create_by!(email: email, tenant_id: tenant.id) do |a|
          a.status = :verified
          a.role   = :member
          a.tenant = tenant
          a.set_password(password)
        end.tap { |a| a.update_columns(status: Account.statuses[:verified], role: Account.roles[:member]) }
      end
    end

    describe "header Settings link" do
      it "shows Settings link for admin" do
        create_admin
        stub_brain_list_projects(returning: [])
        sign_in_as(email: admin_email, password: admin_password)

        # The link text "Settings" is uppercase via CSS text-transform — match by
        # data-testid + href, not text, to avoid CSS dependency.
        # sauce-a65a: Settings link points to /settings, not /settings/invites.
        # The link lives inside the user-menu panel (display:none when closed);
        # use visible: :all so Capybara finds it without opening the menu.
        expect(page).to have_css('a[data-testid="settings-link"][href="/settings"]', visible: :all)
      end

      it "shows Settings link for member (self-serve password change; admin-only sections gated server-side per sauce-c6zs)" do
        create_member
        stub_brain_list_projects(returning: [])
        sign_in_as(email: member_email, password: member_password)

        expect(page).to have_css('a[data-testid="settings-link"][href="/settings"]', visible: :all)
      end
    end

    describe "invite form (/settings/invites/new)" do
      before { create_admin }

      it "renders the invite form for an admin" do
        stub_brain_list_projects(returning: [])
        sign_in_as(email: admin_email, password: admin_password)

        visit "/settings/invites/new"
        expect(page).to have_current_path("/settings/invites/new", ignore_query: true)
        expect(page).to have_field("invite_email")
        expect(page).to have_select("invite_role")
        expect(page).to have_button("Send invite")
      end

      it "redirects member away from /settings/invites/new (403 → /projects)" do
        create_member
        stub_brain_list_projects(returning: [])
        sign_in_as(email: member_email, password: member_password)

        visit "/settings/invites/new"

        # render_forbidden redirects HTML to /projects with a flash alert.
        expect(page).to have_current_path("/projects", ignore_query: true)
        expect(page).to have_text("You don't have permission to do that.")
      end

      context "with valid submission" do
        it "shows the accept URL and Copy link button" do
          stub_brain_list_projects(returning: [])
          sign_in_as(email: admin_email, password: admin_password)

          visit "/settings/invites/new"
          fill_in "invite_email", with: "newteammate@example.com"
          select "Member", from: "invite_role"
          submit_invite_form

          expect(page).to have_text("Invite ready")
          expect(page).to have_field("accept_url")
          accept_url_value = find_field("accept_url").value
          # Must be absolute (scheme + host) so admin can paste it directly.
          expect(accept_url_value).to match(%r{\Ahttps?://[^/]+/invites/[^/]+/[^/]+/accept\z})
          expect(page).to have_button("Copy link")
        end

        it "clicking Copy link fires the Stimulus clipboard controller (button shows 'Copied!')" do
          stub_brain_list_projects(returning: [])
          sign_in_as(email: admin_email, password: admin_password)

          visit "/settings/invites/new"
          fill_in "invite_email", with: "clipboard-test@example.com"
          select "Member", from: "invite_role"
          submit_invite_form

          expect(page).to have_button("Copy link")

          # Verify the Stimulus controller data attributes are correctly wired
          clipboard_container = find("[data-controller='clipboard']")
          source_input = clipboard_container.find("[data-clipboard-target='source']")
          expect(source_input[:readonly]).to be_truthy

          # Isolate Stimulus wiring from browser clipboard permissions
          # (headless Chrome may deny them). See ClipboardStub.
          stub_navigator_clipboard(:resolve)

          # Click the copy button — if the Stimulus controller is connected,
          # the button text changes to "Copied!" within ~1.5 s (the setTimeout).
          # If it stays "Copy link", the controller is not responding.
          click_button "Copy link"
          expect(page).to have_button("Copied!", wait: 4)
        end

        it "shows a failure indicator and auto-selects the accept URL when clipboard write rejects" do
          stub_brain_list_projects(returning: [])
          sign_in_as(email: admin_email, password: admin_password)

          visit "/settings/invites/new"
          fill_in "invite_email", with: "clipboard-reject@example.com"
          select "Member", from: "invite_role"
          submit_invite_form

          expect(page).to have_button("Copy link")

          # Install a rejecting clipboard mock BEFORE clicking Copy.
          stub_navigator_clipboard(:reject)

          click_button "Copy link"

          # On rejection, the controller should flip the button label to a
          # human-readable failure cue (matches "Copy failed" substring).
          expect(page).to have_button("Copy failed — select manually", wait: 4)

          # And the readonly accept_url input should be auto-selected so the
          # admin can fall back to manual select+copy (Cmd/Ctrl-C).
          selection_matches_url = page.evaluate_script(<<~JS)
            (function() {
              var el = document.querySelector("[data-clipboard-target='source']");
              if (!el) return false;
              var selected = el.value.substring(el.selectionStart, el.selectionEnd);
              return selected.length > 0 && selected === el.value;
            })()
          JS
          expect(selection_matches_url).to be(true)
        end

        it "does not throw or mutate detached nodes when the controller disconnects mid-timeout" do
          stub_brain_list_projects(returning: [])
          sign_in_as(email: admin_email, password: admin_password)

          visit "/settings/invites/new"
          fill_in "invite_email", with: "clipboard-disconnect@example.com"
          select "Member", from: "invite_role"
          submit_invite_form

          expect(page).to have_button("Copy link")

          # Track unhandled promise rejections + uncaught errors so we can
          # assert the disconnect path is clean.
          page.execute_script(<<~JS)
            window.__unhandled = false;
            window.addEventListener("unhandledrejection", function() { window.__unhandled = true; });
            window.addEventListener("error", function() { window.__unhandled = true; });
          JS
          stub_navigator_clipboard(:resolve)

          click_button "Copy link"
          expect(page).to have_button("Copied!", wait: 4)

          # Detach the controller element and stash the button reference
          # so we can observe whether the deferred timeout mutates it.
          # A disconnect-safe controller must cancel the timeout in
          # disconnect() so it neither throws nor writes to the orphan.
          page.execute_script(<<~JS)
            var el = document.querySelector("[data-controller='clipboard']");
            window.__detachedButton = el.querySelector("button[data-action]");
            window.__detachedButtonTextAtDetach = window.__detachedButton.textContent;
            el.parentNode.removeChild(el);
          JS

          # Wait past the reset timeout window.
          sleep 2

          unhandled = page.evaluate_script("window.__unhandled === true")
          expect(unhandled).to be(false)

          # The deferred reset must NOT have fired against the detached node.
          # If the controller had cancelled the timeout on disconnect, the
          # button text remains whatever it was at detach ("Copied!").
          # The current (buggy) implementation will have rewritten it to
          # "Copy link" via the leaked setTimeout closure.
          text_after = page.evaluate_script("window.__detachedButton.textContent")
          text_at_detach = page.evaluate_script("window.__detachedButtonTextAtDetach")
          expect(text_after).to eq(text_at_detach)
        end
      end

      context "with invalid submission" do
        before do
          stub_brain_list_projects(returning: [])
          sign_in_as(email: admin_email, password: admin_password)
          visit "/settings/invites/new"
        end

        it "shows errors for blank email" do
          fill_in "invite_email", with: ""
          select "Member", from: "invite_role"
          submit_invite_form

          expect(page).to have_text("can't be blank").or(have_text("is invalid"))
        end

        it "shows errors for invalid email format" do
          fill_in "invite_email", with: "not-an-email"
          select "Member", from: "invite_role"
          # Chrome's type="email" constraint validation blocks non-email values
          # before they reach the server. Use execute_script to bypass browser
          # HTML5 validation and exercise server-side format checking directly.
          page.execute_script("document.querySelector('form[action=\"/settings/invites\"]').submit()")

          expect(page).to have_text("is invalid")
        end

        it "shows errors when admin invites themselves (self-invite)" do
          fill_in "invite_email", with: admin_email
          select "Member", from: "invite_role"
          submit_invite_form

          expect(page).to have_text("cannot be your own address")
        end
      end
    end
  end
end
