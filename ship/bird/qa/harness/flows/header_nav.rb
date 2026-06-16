# frozen_string_literal: true

require_relative "../lib/flow"

module QA
  module Harness
    module Flows
      class HeaderNav < Flow
        name "header_nav"
        paths "app/views/header_component.rb",
              "app/views/layouts/**/*"

        def run(session)
          session.sign_in
          session.goto("/projects")
          session.await('[data-testid="tenant-name"]')
          session.screenshot("header-with-tenant")

          session.click("#user-menu-trigger")
          session.await('[data-testid="account-email"]')
          session.screenshot("user-menu-open")

          session.click('[data-testid="team-link"]')
          session.await('[id^="team_member_"]', timeout: 10)
          session.screenshot("landed-on-team")
        end
      end
    end
  end
end
