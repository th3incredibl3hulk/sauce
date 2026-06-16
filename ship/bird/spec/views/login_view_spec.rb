# frozen_string_literal: true

require "rails_helper"

# LoginView Phlex view spec. The view receives a `rodauth:` kwarg; we pass
# a fake object so the spec is independent of the actual rodauth runtime.
RSpec.describe "LoginView", type: :unit do
  def fake_rodauth(create_account_route: nil)
    obj = Object.new
    obj.define_singleton_method(:login_path)        { "/login" }
    obj.define_singleton_method(:create_account_path) { "/create-account" }
    obj.define_singleton_method(:has_password?)      { true }
    obj.define_singleton_method(:create_account_route) { create_account_route }
    obj
  end

  def render_view(rodauth: fake_rodauth)
    view = LoginView.new(rodauth: rodauth)
    controller = ApplicationController.new
    controller.request = ActionDispatch::TestRequest.create
    vc = controller.view_context
    view.render_in(vc)
  end

  describe "structure" do
    subject(:doc) { Capybara::Node::Simple.new(render_view) }

    it "posts the form to /login" do
      expect(doc).to have_css('form[action="/login"][method="post"]')
    end

    it "renders an email input named 'login'" do
      expect(doc).to have_css('input[name="login"]')
    end

    it "renders a password input named 'password'" do
      expect(doc).to have_css('input[type="password"][name="password"]')
    end

    it "renders a CSRF authenticity_token hidden input" do
      expect(doc).to have_css('input[type="hidden"][name="authenticity_token"]', visible: :all)
    end

    it "applies the Pentagram CTA accent class on the submit button" do
      submit = doc.find('button[type="submit"]', visible: :all)
      expect(submit[:class]).to include("bg-accent")
    end

    # mutation-guard: catches removal of `data: { turbo: false }` on the login
    # form. Without it, Turbo intercepts the submission and rodauth's redirect
    # behavior changes (Turbo turns 302 into a 422 form re-render path), which
    # silently breaks login UX.
    it "opts the form out of Turbo via data-turbo='false'" do
      form = doc.find('form[action="/login"]')
      expect(form["data-turbo"]).to eq("false")
    end
  end

  # The redirect_url hidden input was removed (#13, #14, #50). The session-
  # stored path drives the actual post-login redirect via rodauth's
  # login_return_to_requested_location? — rendering it in the form was dead
  # code that misled future devs into thinking the POST handler consumed it.
  describe "redirect_url echo from the rodauth session" do
    it "does NOT render a redirect_url hidden input even when the session has a stashed path" do
      rodauth = fake_rodauth
      rodauth.define_singleton_method(:session) { { login_redirect: "/projects/abc-123" } }
      doc = Capybara::Node::Simple.new(LoginView.new(rodauth: rodauth).render_in(
        ApplicationController.new.tap { |c| c.request = ActionDispatch::TestRequest.create }.view_context
      ))
      expect(doc).not_to have_css('input[name="redirect_url"]', visible: :all)
    end

    it "does NOT render a redirect_url hidden input when the session has no stashed path" do
      rodauth = fake_rodauth
      rodauth.define_singleton_method(:session) { {} }
      doc = Capybara::Node::Simple.new(LoginView.new(rodauth: rodauth).render_in(
        ApplicationController.new.tap { |c| c.request = ActionDispatch::TestRequest.create }.view_context
      ))
      expect(doc).not_to have_css('input[name="redirect_url"]', visible: :all)
    end

    # Regression guard for the redirect_url removal. The view must not
    # depend on rodauth.session at all — otherwise a future addition that
    # reads session[:login_redirect] (e.g. to "helpfully" prefill a hidden
    # field) would re-introduce dead code AND blow up in any code path
    # where the session lookup raises (rodauth not yet routed, session
    # store misconfigured, etc.). Renders successfully and emits no
    # redirect_url input even when session-access explodes.
    it "renders successfully when rodauth.session raises (and emits no redirect_url input)" do
      rodauth = fake_rodauth
      rodauth.define_singleton_method(:session) { raise "session unavailable" }
      view = LoginView.new(rodauth: rodauth)
      controller = ApplicationController.new
      controller.request = ActionDispatch::TestRequest.create
      vc = controller.view_context

      html = nil
      expect { html = view.render_in(vc) }.not_to raise_error
      doc = Capybara::Node::Simple.new(html)
      expect(doc).not_to have_css('input[name="redirect_url"]', visible: :all)
      # Sanity: the form itself still renders (this is a real page, not an empty string).
      expect(doc).to have_css('form[action="/login"][method="post"]')
    end
  end

  describe "create-account link visibility" do
    around do |example|
      saved = ENV["BIRD_OPEN_SIGNUP"]
      ENV["BIRD_OPEN_SIGNUP"] = flag
      example.run
    ensure
      ENV["BIRD_OPEN_SIGNUP"] = saved
    end

    context "when BIRD_OPEN_SIGNUP=1" do
      let(:flag) { "1" }

      it "renders a link to /create-account" do
        doc = Capybara::Node::Simple.new(render_view(rodauth: fake_rodauth(create_account_route: "create-account")))
        expect(doc).to have_css('a[href="/create-account"]')
      end
    end

    context "when BIRD_OPEN_SIGNUP is unset" do
      let(:flag) { nil }

      it "does NOT render a link to /create-account" do
        doc = Capybara::Node::Simple.new(render_view(rodauth: fake_rodauth(create_account_route: nil)))
        expect(doc).not_to have_css('a[href="/create-account"]')
      end
    end
  end
end
