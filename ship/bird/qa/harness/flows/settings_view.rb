# frozen_string_literal: true

require_relative "../lib/flow"

module QA
  module Harness
    module Flows
      class SettingsView < Flow
        name "settings_view"
        paths "app/views/settings_view.rb",
              "app/controllers/settings_controller.rb"

        def run(session)
          session.sign_in
          session.goto("/settings")
          session.await("#tenant_name", timeout: 10)
          session.screenshot("settings-page")

          # Scroll to the danger zone so the danger heading is in frame
          session.evaluate("window.scrollTo(0, document.body.scrollHeight)")
          session.screenshot("settings-account-and-danger")
        end
      end
    end
  end
end
