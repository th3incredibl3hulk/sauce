# frozen_string_literal: true

require_relative "../lib/flow"

module QA
  module Harness
    module Flows
      class TeamDemote < Flow
        name "team_demote"
        paths "app/views/settings/team/**/*",
              "app/controllers/settings/team*",
              "app/javascript/controllers/team_*"

        def run(session)
          # 1. Sign in
          session.sign_in

          # 2. Screenshot after login
          session.screenshot("post-login")

          # 3. Navigate to team settings
          session.goto("/settings/team")

          # 4. Wait for member rows to appear
          session.await('[id^="team_member_"]')

          # 5. Screenshot team settings page
          session.screenshot("settings-team")

          # 6. Find a peer admin row (admin, not the current user)
          rows_info = session.evaluate(<<~JS)
            Array.from(document.querySelectorAll('[id^="team_member_"]')).map(row => {
              const email = row.querySelector('p')?.textContent?.trim()
              const role  = row.querySelectorAll('p')[1]?.textContent?.trim()
              const trig  = row.querySelector('[data-test-id="member-actions-trigger"]')
              return { id: row.id, email, role, hasTrigger: !!trig }
            })
          JS

          peer = rows_info.find do |r|
            r["role"].to_s.downcase == "admin" && r["email"] != ENV["HARNESS_EMAIL"]
          end
          raise "no peer-admin row found on /settings/team — seed a second admin first" unless peer

          peer_id    = peer["id"]
          account_id = peer_id.sub("team_member_", "")

          # 7. Open the dropdown for the peer admin row
          session.click("##{peer_id} [data-test-id=\"member-actions-trigger\"]")

          # 8. Screenshot with dropdown open
          session.screenshot("dropdown-open")

          # 9-10. Click "Make member" inside the dropdown (excludes any button inside a dialog)
          session.evaluate(<<~JS)
            (function(){
              var row = document.getElementById('#{peer_id}');
              var btn = Array.from(row.querySelectorAll('button'))
                           .find(function(b){ return b.textContent.trim() === 'Make member' && !b.closest('[role="dialog"]'); });
              btn && btn.click();
            })()
          JS

          # 11. Wait for the demote confirm dialog to appear
          session.await('[role="dialog"]')

          # 12. Screenshot the demote dialog
          session.screenshot("demote-dialog")

          # 13. Click the confirm button inside the demote dialog.
          # The demote dialog wrapper has id="confirm-dialog-demote-<account_id>".
          # The submit button inside has type="submit" and text "Make member".
          demote_confirm = "#confirm-dialog-demote-#{account_id} [role=\"dialog\"] button[type=\"submit\"]"
          session.click(demote_confirm)

          # 14. Wait until the role cell for the peer row reads "Member"
          session.await_predicate(timeout: 10) do |s|
            s.evaluate("document.querySelector('##{peer_id} p:nth-of-type(2)')?.textContent?.trim()") == "Member"
          end

          # 15. Screenshot after demotion
          session.screenshot("post-demote")
        end
      end
    end
  end
end
