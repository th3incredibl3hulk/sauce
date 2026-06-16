# frozen_string_literal: true

# LoginView — Phlex login form. Rendered by app/views/rodauth/login.html.erb.
class LoginView < ApplicationView
  include SharedClasses

  def initialize(rodauth:)
    @rodauth = rodauth
  end

  def view_template
    div(class: AUTH_SHELL) do
      # Left: form
      div(class: AUTH_FORM_COL) do
        p(class: AUTH_EYEBROW) { "Welcome back" }
        h1(class: AUTH_TITLE) { "Sign in" }

        form(action: @rodauth.login_path, method: "post", data: { turbo: "false" }) do
          input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)

          div(class: AUTH_FIELD) do
            label(for: "login", class: AUTH_LABEL) { "Email" }
            input(
              type:         "email",
              id:           "login",
              name:         "login",
              class:        AUTH_INPUT,
              required:     true,
              autocomplete: "username",
              placeholder:  "you@example.com"
            )
          end

          div(class: AUTH_FIELD) do
            label(for: "password", class: AUTH_LABEL) { "Password" }
            input(
              type:         "password",
              id:           "password",
              name:         "password",
              class:        AUTH_INPUT,
              required:     true,
              autocomplete: "current-password"
            )
          end

          button(type: "submit", class: AUTH_SUBMIT) { "Sign in" }
        end

        if signup_enabled?
          p(class: AUTH_FOOTER) do
            plain "No account? "
            a(href: @rodauth.create_account_path, class: AUTH_FOOTER_LNK) { "Create one" }
          end
        end
      end

      # Hairline divider
      div(class: AUTH_DIVIDER, aria: { hidden: "true" })

      # Right: brand statement
      div(class: AUTH_BRAND_COL) do
        p(class: AUTH_BRAND_EYEBROW) { "Context Engine" }
        h2(class: AUTH_BRAND_HEADING) do
          plain "Your knowledge,"
          br
          plain "made retrievable."
        end
        p(class: BRAND_BODY) do
          "Context Engine surfaces what your team knows — structured, searchable, and ready for your agents."
        end
      end
    end
  end

  private

  def signup_enabled?
    return false unless ENV["BIRD_OPEN_SIGNUP"] == "1"
    @rodauth.respond_to?(:create_account_route) && @rodauth.create_account_route
  rescue StandardError
    false
  end
end
