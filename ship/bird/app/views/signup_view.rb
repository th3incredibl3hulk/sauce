# frozen_string_literal: true

# SignupView — Phlex create-account form. Rendered by rodauth/create_account.html.erb.
# Only reachable when BIRD_OPEN_SIGNUP=1 (enforced by before_create_account_route).
class SignupView < ApplicationView
  include SharedClasses

  def initialize(rodauth:)
    @rodauth = rodauth
  end

  def view_template
    div(class: AUTH_SHELL) do
      # Left: form
      div(class: AUTH_FORM_COL) do
        p(class: AUTH_EYEBROW) { "Get started" }
        h1(class: AUTH_TITLE) { "Create an account" }

        form(action: @rodauth.create_account_path, method: "post", data: { turbo: "false" }) do
          input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)

          div(class: AUTH_FIELD) do
            label(for: "login", class: AUTH_LABEL) { "Email" }
            input(type: "email", id: "login", name: "login", class: AUTH_INPUT, required: true,
                  autocomplete: "username", placeholder: "you@example.com")
          end

          div(class: AUTH_FIELD) do
            label(for: "password", class: AUTH_LABEL) { "Password" }
            input(type: "password", id: "password", name: "password", class: AUTH_INPUT, required: true,
                  autocomplete: "new-password")
          end

          div(class: AUTH_FIELD) do
            label(for: "password-confirm", class: AUTH_LABEL) { "Confirm password" }
            input(type: "password", id: "password-confirm", name: "password-confirm", class: AUTH_INPUT,
                  required: true, autocomplete: "new-password")
          end

          button(type: "submit", class: AUTH_SUBMIT) { "Create account" }
        end
      end

      # Hairline divider
      div(class: AUTH_DIVIDER, aria: { hidden: "true" })

      # Right: brand statement
      div(class: AUTH_BRAND_COL) do
        p(class: AUTH_BRAND_EYEBROW) { "Context Engine" }
        h2(class: AUTH_BRAND_HEADING) do
          plain "One place for"
          br
          plain "everything you know."
        end
        p(class: AUTH_BRAND_BODY) do
          "Connect your sources, build structured context, and let your agents work from a single ground truth."
        end
      end
    end
  end
end
