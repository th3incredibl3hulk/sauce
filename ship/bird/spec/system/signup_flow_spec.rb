# frozen_string_literal: true

require "rails_helper"

capybara_available = begin
  require "capybara"
  true
rescue Gem::LoadError, LoadError
  false
end

unless capybara_available
  RSpec.describe "Signup flow (SKIPPED: capybara not bundled)", type: :unit do
    it "is skipped because capybara is not in the Gemfile" do
      skip "capybara is not in the Gemfile"
    end
  end
else
  RSpec.describe "Signup flow (BIRD_OPEN_SIGNUP=1)", type: :system do
    include BrainStub
    include FinchTenantSetup

    around do |example|
      saved = ENV["BIRD_OPEN_SIGNUP"]
      ENV["BIRD_OPEN_SIGNUP"] = "1"
      example.run
    ensure
      ENV["BIRD_OPEN_SIGNUP"] = saved
    end

    let(:new_email)    { "newbie-#{SecureRandom.hex(4)}@finch.local" }
    let(:new_password) { "shiny-pw-#{SecureRandom.hex(4)}" }

    it "lets a new account sign up and lands on /projects with email shown" do
      stub_brain_list_projects(returning: [])

      visit "/create-account"
      fill_in "login", with: new_email
      fill_in "password", with: new_password
      # rodauth's password-confirm field — Phlex view should render input[name="password-confirm"]
      find('input[name="password-confirm"]').set(new_password)
      click_on "Create account"

      expect(page).to have_current_path("/projects", ignore_query: true)
      expect(page).to have_css('header [data-testid="account-email"]',
                               text: new_email)
    end
  end
end
