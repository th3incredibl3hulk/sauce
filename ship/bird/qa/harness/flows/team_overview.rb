# frozen_string_literal: true

require_relative "../lib/flow"

module QA
  module Harness
    module Flows
      class TeamOverview < Flow
        name "team_overview"
        paths "app/views/settings/team/**/*",
              "app/controllers/settings/team*"

        def run(session)
          session.sign_in
          session.goto("/settings/team")
          session.await('[id^="team_member_"]', timeout: 10)
          session.screenshot("team-listing")

          # The invite form is embedded on /settings/team (`#team-invite-form`).
          session.evaluate("document.querySelector('#team-invite-form')?.scrollIntoView({block: 'center'})")
          session.await('input[name="invite[email]"]', timeout: 10)
          session.screenshot("invite-form-inline")
        end
      end
    end
  end
end
