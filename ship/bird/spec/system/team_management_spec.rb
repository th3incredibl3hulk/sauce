# frozen_string_literal: true

require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Team management (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  # End-to-end coverage of /settings/team:
  #   - admin loads page (eyebrow + heading + own row visible)
  #   - admin sends invite → new row appears via turbo_stream append, Copy
  #     link is rendered inline.
  #   - admin signs out, accepts the invite as the new user, logs back in,
  #     and the new account appears in the member list.
  #   - admin demotes a member → row replaces without page reload.
  #   - admin removes a member via modal-confirm → row disappears.
  #   - admin revokes a pending invite via modal-confirm → row disappears.
  #   - member visiting /settings/team is redirected with a forbidden flash.
  RSpec.describe "Team management", type: :system do
    include BrainStub
    include FinchTenantSetup

    let(:admin_email)    { "admin-team-#{SecureRandom.hex(4)}@finch.local" }
    let(:admin_password) { "admin-team-pw" }

    let(:member_email)    { "member-team-#{SecureRandom.hex(4)}@finch.local" }
    let(:member_password) { "member-team-pw" }

    before { stub_brain_list_projects(returning: []) }

    describe "page shell (admin)" do
      it "renders the Pentagram editorial heading and lists the current admin" do
        create_admin(email: admin_email, password: admin_password)
        sign_in_as(email: admin_email, password: admin_password)
        visit "/settings/team"

        expect(page).to have_current_path("/settings/team", ignore_query: true)
        expect(page).to have_text("Team")
        expect(page).to have_text(admin_email)
      end
    end

    describe "send invite" do
      it "appends the new invite row inline (turbo_stream) with an accept URL" do
        create_admin(email: admin_email, password: admin_password)
        sign_in_as(email: admin_email, password: admin_password)
        visit "/settings/team"

        invitee_email = "invitee-#{SecureRandom.hex(4)}@finch.local"
        fill_in "invite_email", with: invitee_email
        select "Member", from: "invite_role"
        click_button "Send invite"

        expect(page).to have_text(invitee_email, wait: 5)
        # Accept URL is rendered inline for the freshly-created invite row.
        expect(page).to have_field("accept_url", wait: 5)
      end

      it "re-renders the form inline with an error on duplicate pending email" do
        admin = create_admin(email: admin_email, password: admin_password)
        ActsAsTenant.with_tenant(Tenant.find_by!(slug: Tenant::FINCH_SLUG)) do
          create(:invite, tenant: admin.tenant, invited_by: admin, email: "dup-sys@finch.local")
        end
        sign_in_as(email: admin_email, password: admin_password)
        visit "/settings/team"

        fill_in "invite_email", with: "dup-sys@finch.local"
        select "Member", from: "invite_role"
        click_button "Send invite"

        # Designer §10: 422 replaces the form inline; the validator's :taken
        # message must be visible to the admin.
        expect(page).to have_text("has already been taken", wait: 5)
      end
    end

    describe "invite acceptance E2E" do
      it "shows the new account in the member list after the invitee accepts" do
        admin = create_admin(email: admin_email, password: admin_password)
        sign_in_as(email: admin_email, password: admin_password)
        visit "/settings/team"

        invitee_email = "joiner-#{SecureRandom.hex(4)}@finch.local"
        fill_in "invite_email", with: invitee_email
        select "Member", from: "invite_role"
        click_button "Send invite"

        expect(page).to have_field("accept_url", wait: 5)
        accept_url = find_field("accept_url").value
        # sauce-odip: the field must be an absolute URL the admin can paste directly.
        expect(accept_url).to match(%r{\Ahttps?://[^/]+/invites/[A-Za-z0-9_-]+/[A-Za-z0-9_-]+/accept\z})

        sign_out

        # The rendered accept_url is absolute (sauce-odip — http://example.com/...
        # in the test env), but Capybara/Cuprite must visit the test server,
        # not navigate off to example.com. Visit the path portion only.
        visit URI.parse(accept_url).request_uri
        # Acceptance form should pre-fill the email and demand a password.
        fill_in "account[password]", with: "joined-#{SecureRandom.hex(4)}A1!"
        # Different surfaces name the confirmation field differently; fill
        # both if present so this spec is robust to either rendering.
        if page.has_field?("account[password_confirmation]", wait: 1)
          fill_in "account[password_confirmation]", with: page.find_field("account[password]").value
        end
        click_button("Accept invitation")

        # After acceptance, the new account should be logged in — sign them
        # out, log back in as admin, and verify visibility.
        sign_out

        sign_in_as(email: admin_email, password: admin_password)
        visit "/settings/team"
        expect(page).to have_text(invitee_email, wait: 5)
        # Admin's identity is unrelated to admin variable, but ensure the
        # original admin row still appears.
        expect(page).to have_text(admin.email)
      end
    end

    describe "role change (turbo_stream replace)" do
      it "updates the row without a full page reload" do
        create_admin(email: admin_email, password: admin_password)
        member = create_member(email: member_email, password: member_password)
        sign_in_as(email: admin_email, password: admin_password)
        visit "/settings/team"

        within "#team_member_#{member.id}" do
          # Reveal the actions dropdown — ⋯ button.
          find('[data-test-id="member-actions-trigger"]').click
          click_button("Make admin")
        end

        # Row content updates in place to reflect "Admin".
        expect(page).to have_css("#team_member_#{member.id}", text: "ADMIN", wait: 5)
      end

      # A1 regression: after the turbo_stream replace the re-rendered row must
      # still expose the ⋯ dropdown for the admin viewer. Currently FAILS because
      # the controller omits viewer_is_admin: from the MemberRowComponent.new call
      # in #update → kwarg defaults to false → dropdown trigger disappears.
      it "re-rendered row still shows the member-actions-trigger for the admin viewer (A1)" do
        create_admin(email: admin_email, password: admin_password)
        member = create_member(email: member_email, password: member_password)
        sign_in_as(email: admin_email, password: admin_password)
        visit "/settings/team"

        within "#team_member_#{member.id}" do
          find('[data-test-id="member-actions-trigger"]').click
          click_button("Make admin")
        end

        # Wait for the turbo_stream replace to land.
        expect(page).to have_css("#team_member_#{member.id}", text: "ADMIN", wait: 5)

        # The ⋯ trigger must still be present after the replace — the viewer
        # is still an admin and must be able to perform further role changes.
        within "#team_member_#{member.id}" do
          expect(page).to have_css('[data-test-id="member-actions-trigger"]')
        end
      end
    end

    # Regression test for H2: demote confirm dialog was previously scoped inside
    # the dropdown, so closing the dropdown also destroyed the dialog. After the
    # fix the dialog is hoisted outside the dropdown — it is a sibling of the
    # row div rather than a descendant of the dropdown div — and must remain
    # reachable in the DOM after the dropdown closes.
    describe "admin→member demote flow (H2 regression)" do
      let(:second_admin_email)    { "admin2-team-#{SecureRandom.hex(4)}@finch.local" }
      let(:second_admin_password) { "admin2-team-pw" }

      # Two admins required so the lone-admin guard does NOT fire. The shared
      # setup creates both, signs in as admin 1, and lands on /settings/team.
      # Scoped to a nested context so the "openById guard clauses" describe
      # below — which only needs a single admin and injects its own DOM — is
      # unaffected.
      context "with two admins" do
        let!(:other_admin) { create_admin(email: second_admin_email, password: second_admin_password) }

        before do
          create_admin(email: admin_email, password: admin_password)
          sign_in_as(email: admin_email, password: admin_password)
          visit "/settings/team"
        end

      it "shows the confirm dialog after the dropdown closes, then updates the row to Member" do
        demote_dialog_id = "confirm-dialog-demote-#{other_admin.id}"

        # Open dropdown for the other admin row.
        within "#team_member_#{other_admin.id}" do
          find('[data-test-id="member-actions-trigger"]').click
          # Wait for dropdown to be visible before clicking the action button.
          expect(page).to have_button("Make member", wait: 3)
          click_button("Make member")
        end

        # H2 regression: the demote dialog wrapper must exist in the DOM
        # OUTSIDE the dropdown — so it persists after the dropdown closes.
        # The wrapper is a direct child of the turbo_frame (not the dropdown
        # div), confirmed by the selector matching the frame child.
        expect(page).to have_css("#team_member_#{other_admin.id} > ##{demote_dialog_id}", wait: 2)

        # The dialog must open via the Stimulus confirm-dialog controller's
        # openById path — assert on the interior submit button being visible
        # (not just the wrapper) so the assertion binds the interactive state
        # of the dialog, not a wrapper that may race opacity/transform
        # transitions.
        within("##{demote_dialog_id}") do
          expect(page).to have_button("Make member", wait: 3)
        end

        # The cross-controller openById path must hand the original trigger
        # element through to the dialog's controller so focus can restore on
        # close. Pre-fix this was clobbered by open(null) — verify it survived.
        trigger_preserved = page.evaluate_script(<<~JS)
          (() => {
            if (!window.Stimulus) return 'STIMULUS_MISSING';
            const wrapper = document.getElementById('#{demote_dialog_id}');
            const ctrl = window.Stimulus.getControllerForElementAndIdentifier(wrapper, 'confirm-dialog');
            return Boolean(ctrl && ctrl._triggerElement);
          })()
        JS
        expect(trigger_preserved).not_to eq("STIMULUS_MISSING")
        expect(trigger_preserved).to be true

        # Confirm the demotion via the submit button inside the now-visible dialog.
        within("##{demote_dialog_id}") do
          click_button("Make member")
        end

        # Row updates in place to reflect "Member".
        expect(page).to have_css("#team_member_#{other_admin.id}", text: "Member", wait: 5)
      end

      it "clears _triggerElement on close after openById" do
        demote_dialog_id = "confirm-dialog-demote-#{other_admin.id}"

        # Open dropdown for the other admin row and fire openById.
        within "#team_member_#{other_admin.id}" do
          find('[data-test-id="member-actions-trigger"]').click
          expect(page).to have_button("Make member", wait: 3)
          click_button("Make member")
        end

        within("##{demote_dialog_id}") do
          expect(page).to have_button("Make member", wait: 3)
        end

        # Close via Esc keypress rather than clicking "Cancel" — exercises
        # the keydown handler (line 81 of confirm_dialog_controller.js) AND
        # decouples this assertion from the dialog's button copy. Same
        # close() code path runs either way.
        find("body").send_keys(:escape)

        # close() sets panelTarget.style.display = "none" — assert the dialog
        # panel is no longer visible. Capybara's visible: :hidden matches
        # elements present in the DOM but not visible. Together with the
        # _triggerElement-null assertion below this covers two of the three
        # things close() does (display reset + reference clear); the third
        # (focus restoration) is intentionally not asserted because the
        # original trigger lives inside a now-hidden dropdown menu and
        # focus() on hidden elements is unreliable across browsers.
        expect(page).to have_css("##{demote_dialog_id} [role='dialog']", visible: :hidden)

        # After close() runs, _triggerElement should be nulled (line 76 of
        # confirm_dialog_controller.js). Deterministic across browsers.
        trigger_cleared = page.evaluate_script(<<~JS)
          (() => {
            if (!window.Stimulus) return 'STIMULUS_MISSING';
            const wrapper = document.getElementById('#{demote_dialog_id}');
            const ctrl = window.Stimulus.getControllerForElementAndIdentifier(wrapper, 'confirm-dialog');
            return !ctrl._triggerElement;
          })()
        JS
        expect(trigger_cleared).not_to eq("STIMULUS_MISSING")
        expect(trigger_cleared).to be true
      end
      end

      describe "openById guard clauses" do
        # confirm_dialog_controller.js#openById has three early-return guards:
        #   1. !targetId        — no data-confirm-dialog-target-id-param
        #   2. !wrapperEl       — referenced ID does not exist in the DOM
        #   3. !target          — wrapper exists but has no confirm-dialog controller
        # Each MUST silently no-op: no dialog opens, no JS console error.
        # Cuprite's js_errors: true would fail the example on any uncaught error.

        # Stimulus binds controllers asynchronously via MutationObserver, so
        # an injected trigger button is not actionable the instant appendChild
        # returns. Without this wait, the subsequent click may land before
        # the action handler is bound — openById never fires and the test
        # would pass for the wrong reason (no dialog opens because nothing
        # ran, not because the guard returned).
        def wait_for_confirm_dialog_binding(element_id)
          Timeout.timeout(2) do
            loop do
              bound = page.evaluate_script(<<~JS)
                (() => {
                  if (!window.Stimulus) return false;
                  const el = document.getElementById('#{element_id}');
                  if (!el) return false;
                  return Boolean(window.Stimulus.getControllerForElementAndIdentifier(el, 'confirm-dialog'));
                })()
              JS
              break if bound
              sleep 0.05
            end
          end
        rescue Timeout::Error
          raise "Stimulus never bound a confirm-dialog controller to ##{element_id} within 2s"
        end

        it "no-ops when the trigger has no targetId param" do
          create_admin(email: admin_email, password: admin_password)
          sign_in_as(email: admin_email, password: admin_password)
          visit "/settings/team"

          page.execute_script(<<~JS)
            const btn = document.createElement('button');
            btn.id = 'guard-test-no-target-id';
            btn.textContent = 'Broken trigger (no targetId)';
            btn.setAttribute('data-controller', 'confirm-dialog');
            btn.setAttribute('data-action', 'click->confirm-dialog#openById');
            document.body.appendChild(btn);
          JS

          wait_for_confirm_dialog_binding("guard-test-no-target-id")
          find("#guard-test-no-target-id").click

          expect(page).to have_no_css('[role="dialog"]', visible: true, wait: 1)
        end

        it "no-ops when the targetId param points to a non-existent wrapper" do
          create_admin(email: admin_email, password: admin_password)
          sign_in_as(email: admin_email, password: admin_password)
          visit "/settings/team"

          missing_id = "confirm-dialog-does-not-exist-#{SecureRandom.hex(4)}"
          page.execute_script(<<~JS)
            const btn = document.createElement('button');
            btn.id = 'guard-test-missing-wrapper';
            btn.textContent = 'Broken trigger (missing wrapper)';
            btn.setAttribute('data-controller', 'confirm-dialog');
            btn.setAttribute('data-action', 'click->confirm-dialog#openById');
            btn.setAttribute('data-confirm-dialog-target-id-param', '#{missing_id}');
            document.body.appendChild(btn);
          JS

          wait_for_confirm_dialog_binding("guard-test-missing-wrapper")
          find("#guard-test-missing-wrapper").click

          expect(page).to have_no_css('[role="dialog"]', visible: true, wait: 1)
        end

        it "no-ops when the wrapper exists but has no confirm-dialog controller" do
          create_admin(email: admin_email, password: admin_password)
          sign_in_as(email: admin_email, password: admin_password)
          visit "/settings/team"

          nonce = SecureRandom.hex(4)
          naked_wrapper_id = "naked-wrapper-#{nonce}"
          page.execute_script(<<~JS)
            const wrap = document.createElement('div');
            wrap.id = '#{naked_wrapper_id}';
            // Note: NO data-controller="confirm-dialog" — wrapper exists but
            // Stimulus has not bound a controller to it.
            document.body.appendChild(wrap);

            const btn = document.createElement('button');
            btn.id = 'guard-test-no-controller';
            btn.textContent = 'Broken trigger (no controller on wrapper)';
            btn.setAttribute('data-controller', 'confirm-dialog');
            btn.setAttribute('data-action', 'click->confirm-dialog#openById');
            btn.setAttribute('data-confirm-dialog-target-id-param', '#{naked_wrapper_id}');
            document.body.appendChild(btn);
          JS

          wait_for_confirm_dialog_binding("guard-test-no-controller")
          find("#guard-test-no-controller").click

          expect(page).to have_no_css('[role="dialog"]', visible: true, wait: 1)
        end
      end
    end

    describe "remove member (turbo_stream remove)" do
      it "destroys the row after modal confirmation" do
        create_admin(email: admin_email, password: admin_password)
        member = create_member(email: member_email, password: member_password)
        sign_in_as(email: admin_email, password: admin_password)
        visit "/settings/team"

        within "#team_member_#{member.id}" do
          find('[data-test-id="member-actions-trigger"]').click
          click_button("Remove member")
          # Confirm dialog is a Stimulus-controlled panel scoped to the row's
          # confirm-dialog controller. Click the inner "Remove" submit button
          # by exact label so Capybara 3.40+ doesn't warn on regex locators.
          click_button("Remove", match: :first)
        end

        expect(page).to have_no_css("#team_member_#{member.id}", wait: 5)
      end
    end

    describe "revoke invite (turbo_stream remove)" do
      it "destroys the invite row after modal confirmation" do
        admin = create_admin(email: admin_email, password: admin_password)
        invite = ActsAsTenant.with_tenant(admin.tenant) do
          create(:invite, tenant: admin.tenant, invited_by: admin)
        end
        sign_in_as(email: admin_email, password: admin_password)
        visit "/settings/team"

        within "#team_invite_#{invite.id}" do
          click_button("Revoke")
          # Confirm button inside the row's confirm-dialog panel — exact
          # label "Confirm" avoids regex locator deprecation in Capybara 3.40+.
          click_button("Confirm")
        end

        expect(page).to have_no_css("#team_invite_#{invite.id}", wait: 5)
      end
    end

    describe "member access (sauce-x9y0 — read-only roster)" do
      it "lets members view the roster but hides invite form, pending invites, and row actions; isolates cross-tenant" do
        # Seed an admin in the finch tenant so the roster has both an admin
        # and a member row.
        admin = create_admin(email: admin_email, password: admin_password)

        # Seed a foreign tenant + member to verify cross-tenant isolation.
        foreign_tenant = ActsAsTenant.without_tenant { create(:tenant) }
        foreign_email  = "foreign-member-#{SecureRandom.hex(4)}@other.local"
        ActsAsTenant.without_tenant do
          create(:account, tenant: foreign_tenant, email: foreign_email, role: :member)
        end

        create_member(email: member_email, password: member_password)
        sign_in_as(email: member_email, password: member_password)

        visit "/settings/team"

        # No redirect — page renders for the member.
        expect(page).to have_current_path("/settings/team", ignore_query: true)
        # Roster shows both the admin and the current member.
        expect(page).to have_text(member_email)
        expect(page).to have_text(admin.email)

        # Admin-only sections are NOT rendered for members.
        expect(page).to have_no_text("Invite a teammate")
        expect(page).to have_no_text("Pending invites")

        # No per-row ⋯ action triggers are present anywhere on the page.
        expect(page).to have_no_css('[data-test-id="member-actions-trigger"]')

        # Cross-tenant isolation — foreign tenant's member must not appear.
        expect(page).to have_no_text(foreign_email)
      end
    end
  end
end
