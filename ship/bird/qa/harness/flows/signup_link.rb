# frozen_string_literal: true

require "open3"
require "securerandom"
require_relative "../lib/flow"

module QA
  module Harness
    module Flows
      # Drives the signup-link onboarding flow end-to-end (sauce-nj1r):
      # 1. Operator generates a signup link via rake
      # 2. Recipient opens the link in a fresh browser session (no login)
      # 3. Recipient sets a password
      # 4. Lands logged in to the brand-new tenant
      class SignupLink < Flow
        name "signup_link"
        timeout 240
        paths "app/controllers/signups_controller.rb",
              "app/services/tenants/**/*",
              "app/views/signups/**/*",
              "lib/tasks/tenants.rake"

        def run(session)
          # 1. Generate a fresh signup link via the rake task
          suffix = SecureRandom.hex(3)
          tenant_slug  = "harness#{suffix}"
          tenant_name  = "Harness Demo #{suffix.upcase}"
          admin_email  = "harness-#{suffix}@example.com"

          accept_url = generate_signup_link(tenant_name, tenant_slug, admin_email)
          raise "rake task did not print a signup URL" unless accept_url

          # 2. Open the link (the harness session is already a fresh browser; no prior login)
          path = URI.parse(accept_url).request_uri
          session.goto(path)
          session.await('input[name="account[password]"]', timeout: 10)
          session.screenshot("signup-form")

          # 3. Fill + submit
          password = "Harness-Walkthrough-#{suffix}"
          session.fill('input[name="account[password]"]', password)
          session.fill('input[name="account[password_confirmation]"]', password)
          session.screenshot("signup-form-filled")

          session.evaluate(<<~JS)
            document.querySelector('form[action="#{path}"]').submit()
          JS

          # 4. Should redirect into /projects with a session in the new tenant
          session.await_predicate(timeout: 15) do |s|
            url = s.evaluate("window.location.pathname")
            url == "/projects"
          end
          session.await('[data-testid="tenant-name"]', timeout: 10)
          session.screenshot("logged-in-to-new-tenant")
        end

        private

        def generate_signup_link(name, slug, admin_email)
          env = {
            "PORT" => URI.parse(ENV.fetch("BIRD_PUBLIC_URL")).port.to_s,
            "OPERATOR_LABEL" => "qa-harness"
          }
          cmd = [
            "bundle", "exec", "rake",
            "tenants:create_signup_link[#{name},#{slug},#{admin_email}]"
          ]
          stdout, _stderr, status = Open3.capture3(env, *cmd, chdir: File.expand_path("../../..", __dir__))
          raise "rake task failed (status #{status.exitstatus})" unless status.success?

          match = stdout.match(%r{(https?://[^\s]+/signup/[^\s]+)})
          match && match[1]
        end
      end
    end
  end
end
