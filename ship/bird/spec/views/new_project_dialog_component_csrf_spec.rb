# frozen_string_literal: true

require "rails_helper"

# Regression guard: NewProjectDialogComponent must emit an authenticity_token
# input — this spec exists to catch its accidental removal.
RSpec.describe "NewProjectDialogComponent CSRF (regression)", type: :unit do
  def render_component
    component = NewProjectDialogComponent.new
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    vc = controller.view_context
    component.render_in(vc)
  end

  subject(:doc) { Capybara::Node::Simple.new(render_component) }

  it "emits a hidden authenticity_token input inside the project create form" do
    form = doc.find('form[action="/projects"][method="post"]')
    expect(form).to have_css('input[type="hidden"][name="authenticity_token"]', visible: :all)
  end

  it "the authenticity_token input has a non-empty value" do
    form = doc.find('form[action="/projects"][method="post"]')
    token = form.find('input[type="hidden"][name="authenticity_token"]', visible: :all)[:value]
    expect(token.to_s).not_to be_empty
  end
end
