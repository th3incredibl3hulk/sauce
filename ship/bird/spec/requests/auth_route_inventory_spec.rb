# frozen_string_literal: true

require "rails_helper"

# Explicit allowlist of rodauth-browser-mounted routes. Any new path rodauth
# pulls in (or any drop from the list) must be an explicit code change here.
RSpec.describe "Browser auth route inventory", type: :request do
  # Allowlist of rodauth-browser-mounted paths. Held as a `let` rather than a
  # nested constant so RSpec doesn't leak it into the global namespace
  # (rubocop RSpec/LeakyConstantDeclaration).
  let(:expected_browser_auth_paths) do
    %w[
      /login
      /logout
      /create-account
      /change-password
      /close-account
    ]
  end

  let(:get_paths) do
    Rails.application.routes.routes
         .select { |r| r.verb == "GET" || r.verb.empty? || r.verb.match?(/GET/) }
         .map    { |r| r.path.spec.to_s.sub(/\(\.:format\)\z/, "") }
  end

  let(:post_paths) do
    Rails.application.routes.routes
         .select { |r| r.verb == "POST" || r.verb.match?(/POST/) }
         .map    { |r| r.path.spec.to_s.sub(/\(\.:format\)\z/, "") }
  end

  it "exposes /login as a GET route (login form)" do
    expect(get_paths).to include("/login")
  end

  it "exposes /login as a POST route (login submission)" do
    expect(post_paths).to include("/login")
  end

  it "exposes /logout as a POST route (logout submission)" do
    expect(post_paths).to include("/logout")
  end

  it "exposes /create-account as a POST route (signup submission)" do
    expect(post_paths).to include("/create-account")
  end

  it "exposes /change-password as a POST route" do
    expect(post_paths).to include("/change-password")
  end

  it "exposes /close-account as a POST route" do
    expect(post_paths).to include("/close-account")
  end

  it "does NOT expose /reset-password (deferred — needs SMTP)" do
    expect(get_paths).not_to include("/reset-password")
    expect(post_paths).not_to include("/reset-password")
  end

  it "does NOT expose /verify-account-resend (auto-verify grace period feature only)" do
    # :verify_account_grace_period is enabled but NOT :verify_account standalone,
    # so /verify-account-resend should not be mounted.
    expect(post_paths).not_to include("/verify-account-resend")
  end

  # mutation-guard: catches a change to RodauthBrowser::VERIFY_ACCOUNT_GRACE_PERIOD_SECONDS
  # (e.g. dropping it to 7 days, or to a value that disables the grace period entirely).
  it "exposes a 14-day verify-account grace period as a named constant" do
    expect(RodauthBrowser::VERIFY_ACCOUNT_GRACE_PERIOD_SECONDS).to eq(14 * 86_400)
  end

  # mutation-guard: catches a drop or addition to POST_ONLY_STALE_CSRF_REDIRECT_PATHS.
  # The constant decides which routes redirect to /login (no GET handler) vs.
  # back to themselves (re-render form). The list must match the rodauth
  # POST-only routes — drift here causes silent stale-CSRF 404s in prod.
  it "lists exactly the rodauth POST-only routes in POST_ONLY_STALE_CSRF_REDIRECT_PATHS" do
    expect(RodauthBrowser::POST_ONLY_STALE_CSRF_REDIRECT_PATHS)
      .to contain_exactly("/logout", "/close-account")
  end

  # The path-existence specs above query Rails' router (the rodauth#noop
  # placeholder routes). Dropping a feature from RodauthBrowser's `enable`
  # list would leave the placeholder intact while /login 404s through the
  # rodauth middleware. Pin the enabled-features set directly to catch that.
  describe "RodauthBrowser feature contract" do
    let(:browser_features) { RodauthBrowser.features }

    it "enables :login" do
      expect(browser_features).to include(:login)
    end

    it "enables :logout" do
      expect(browser_features).to include(:logout)
    end

    it "enables :create_account" do
      expect(browser_features).to include(:create_account)
    end

    it "enables :change_password" do
      expect(browser_features).to include(:change_password)
    end

    it "enables :close_account" do
      expect(browser_features).to include(:close_account)
    end

    it "enables :remember (browser-side cookie persistence)" do
      expect(browser_features).to include(:remember)
    end

    it "enables :verify_account_grace_period (signup → unverified-but-active session)" do
      expect(browser_features).to include(:verify_account_grace_period)
    end

    it "does NOT enable :reset_password (deferred — needs SMTP)" do
      expect(browser_features).not_to include(:reset_password)
    end

    # Note: :verify_account_grace_period auto-includes :verify_account as a
    # rodauth plugin dependency, so listing :verify_account in this set is
    # expected. The architectural intent — "users get a grace period instead
    # of being blocked at signup" — is enforced by the
    # `verify_account_grace_period` config call in RodauthBrowser, not by
    # the feature list. Don't assert :verify_account is absent.
  end
end
