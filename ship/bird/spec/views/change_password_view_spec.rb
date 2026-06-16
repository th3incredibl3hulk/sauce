# frozen_string_literal: true

require "rails_helper"

# ChangePasswordView Phlex view spec.
RSpec.describe "ChangePasswordView", type: :unit do
  def fake_rodauth
    obj = Object.new
    obj.define_singleton_method(:change_password_path) { "/change-password" }
    obj.define_singleton_method(:field_error) { |_field| nil }
    obj
  end

  def render_view
    view = ChangePasswordView.new(rodauth: fake_rodauth)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    vc = controller.view_context
    view.render_in(vc)
  end

  subject(:doc) { Capybara::Node::Simple.new(render_view) }

  it "posts the form to /change-password" do
    expect(doc).to have_css('form[action="/change-password"][method="post"]')
  end

  it "renders a 'password' (current password) input" do
    expect(doc).to have_css('input[type="password"][name="password"]')
  end

  it "renders a 'new-password' input" do
    expect(doc).to have_css('input[type="password"][name="new-password"]')
  end

  it "renders a CSRF authenticity_token hidden input" do
    expect(doc).to have_css('input[type="hidden"][name="authenticity_token"]', visible: :all)
  end

  # mutation-guard: catches a regression where the form is rendered without
  # `data-turbo="false"`. Phlex's `data: { turbo: false }` silently drops the
  # attribute (boolean-false → omitted), so the string "false" must be used.
  it "opts the form out of Turbo via data-turbo='false'" do
    form = doc.find('form[action="/change-password"]')
    expect(form["data-turbo"]).to eq("false")
  end
end
