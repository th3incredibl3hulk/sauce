# frozen_string_literal: true

require "rails_helper"

# SignupView Phlex view spec.
RSpec.describe "SignupView", type: :unit do
  def fake_rodauth
    obj = Object.new
    obj.define_singleton_method(:create_account_path) { "/create-account" }
    obj.define_singleton_method(:login_path)          { "/login" }
    obj
  end

  def render_view
    view = SignupView.new(rodauth: fake_rodauth)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    vc = controller.view_context
    view.render_in(vc)
  end

  subject(:doc) { Capybara::Node::Simple.new(render_view) }

  it "posts the form to /create-account" do
    expect(doc).to have_css('form[action="/create-account"][method="post"]')
  end

  it "renders an email input named 'login'" do
    expect(doc).to have_css('input[name="login"]')
  end

  it "renders a password input named 'password'" do
    expect(doc).to have_css('input[type="password"][name="password"]')
  end

  it "renders a password-confirm input" do
    expect(doc).to have_css('input[name="password-confirm"]')
  end

  it "renders a CSRF authenticity_token hidden input" do
    expect(doc).to have_css('input[type="hidden"][name="authenticity_token"]', visible: :all)
  end

  # mutation-guard: catches a regression where the form is rendered without
  # `data-turbo="false"`. Phlex's `data: { turbo: false }` silently drops the
  # attribute (boolean-false → omitted), so the string "false" must be used.
  it "opts the form out of Turbo via data-turbo='false'" do
    form = doc.find('form[action="/create-account"]')
    expect(form["data-turbo"]).to eq("false")
  end
end
