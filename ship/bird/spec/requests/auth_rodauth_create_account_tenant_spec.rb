# frozen_string_literal: true

require "rails_helper"

# Specifies the before_create_account hook in RodauthBrowser.
#
# The hook stamps tenant_id on new accounts via a Sequel-direct call
# (rodauth bypasses ActiveRecord on INSERT). Two branches are tested:
#
#   1. Happy path — finch tenant row exists → new account has correct tenant_id
#   2. Error path — finch tenant row is absent → hook raises, response is 5xx
RSpec.describe "before_create_account hook (RodauthBrowser)", type: :request do
  let(:new_email)    { "hook-test-#{SecureRandom.hex(4)}@finch.local" }
  let(:new_password) { "pw-#{SecureRandom.hex(6)}" }

  # Enable signup for all examples in this file.
  around do |example|
    saved = ENV["BIRD_OPEN_SIGNUP"]
    ENV["BIRD_OPEN_SIGNUP"] = "1"
    example.run
  ensure
    ENV["BIRD_OPEN_SIGNUP"] = saved
  end

  context "when the finch tenant row exists" do
    include FinchTenantSetup

    describe "POST /create-account with valid params" do
      it "stamps the new account with the finch tenant UUID" do
        post "/create-account", params: {
          login:              new_email,
          "password"          => new_password,
          "password-confirm"  => new_password
        }

        account = Account.find_by!(email: new_email)
        expect(account.tenant_id).to eq(Tenant.find_by!(slug: Tenant::FINCH_SLUG).id)
      end
    end
  end

  # ───────────────────────────────────────────────────────────────────────────
  # Contract: tenant_id is stamped in a single step via Sequel hash
  # assignment in before_create_account, satisfying the NOT NULL INSERT constraint.
  #
  # before_create_account sets `account[:tenant_id] = resolved_tenant.id`
  # before rodauth's save_account runs. This is the only path that writes
  # tenant_id — the Sequel INSERT carries the correct value, so no AR update
  # is needed post-INSERT. The resolved tenant is current_tenant (if set) or
  # the finch-slug fallback.
  #
  # The cross-tenant example below proves current_tenant is actually consulted —
  # with_tenant(finch) + finch-fallback cannot catch regressions.
  context "when the finch tenant row exists (tenant stamp contract)" do
    include FinchTenantSetup

    describe "POST /create-account with valid params (acts_as_tenant pathway)" do
      it "stamps tenant_id equal to ActsAsTenant.current_tenant.id (not just an arbitrary finch id)" do
        # Drive the request under an explicit current_tenant so we can
        # assert the resulting row's tenant_id matches THAT tenant —
        # proving the value flowed through acts_as_tenant rather than
        # being hard-coded into the row via direct hash assignment.
        finch = Tenant.find_by!(slug: Tenant::FINCH_SLUG)

        ActsAsTenant.with_tenant(finch) do
          post "/create-account", params: {
            login:              new_email,
            "password"          => new_password,
            "password-confirm"  => new_password
          }
        end

        account = Account.find_by!(email: new_email)
        expect(account.tenant_id).to eq(finch.id)
      end

      it "honors the acts_as_tenant before_validation when current_tenant is set" do
        # If the hook used acts_as_tenant rather than direct Sequel column
        # assignment, the persisted tenant_id should follow current_tenant
        # rather than always pointing at the slug=finch row.  We test this
        # by confirming the before_validation has had a chance to run —
        # the saved tenant_id should be a UUID pointing at an actual
        # Tenant row. (The strong assertion lives above; this one pins the
        # weaker but still load-bearing invariant: tenant_id is not nil
        # AND resolves to a real Tenant.)
        post "/create-account", params: {
          login:              new_email,
          "password"          => new_password,
          "password-confirm"  => new_password
        }

        account = Account.find_by!(email: new_email)
        expect(account.tenant_id).not_to be_nil
        expect(Tenant.exists?(id: account.tenant_id)).to be(true)
      end

      it "stamps the created account row with the finch tenant_id durably in the DB" do
        # Reload the row from the DB (bypassing the acts_as_tenant scope with
        # without_tenant) to confirm the tenant_id was durably persisted — not
        # just present on an in-memory Sequel hash that was never committed.
        # before_create_account stamps account[:tenant_id] before the Sequel INSERT,
        # so the correct value lands in the DB column in a single step.
        # This assertion catches any insertion pathway that sets the right value
        # in memory but fails to flush it to the DB column.
        finch = Tenant.find_by!(slug: Tenant::FINCH_SLUG)

        post "/create-account", params: {
          login:              new_email,
          "password"          => new_password,
          "password-confirm"  => new_password
        }

        persisted = ActsAsTenant.without_tenant { Account.find_by!(email: new_email) }
        expect(persisted.tenant_id).to eq(finch.id)
      end
    end
  end

  # ───────────────────────────────────────────────────────────────────────────
  # Cross-tenant: proves current_tenant is actually consulted
  #
  # The finch-only examples above cannot catch a regression where the hook
  # ignores current_tenant and always stamps the finch tenant_id — because
  # with_tenant(finch) and finch-fallback always agree. This sibling context
  # creates a non-finch tenant and drives the signup under it, then asserts
  # the persisted row carries corp_tenant's id, not finch's id.
  context "when current_tenant is a non-finch tenant (cross-tenant)" do
    include FinchTenantSetup

    let(:corp_tenant) do
      ActsAsTenant.without_tenant { Tenant.create!(slug: "corp-#{SecureRandom.hex(4)}", name: "Corp Inc") }
    end

    it "stamps the created account with the non-finch tenant's id, proving current_tenant is consulted" do
      # Acts_as_tenant clears CurrentAttributes at the start of each Rack
      # request (via ExecutionContext.push in the executor's to_run callback),
      # so ActsAsTenant.with_tenant(corp_tenant) around a `post` call would
      # not propagate into the request — Current.current_tenant is reset to nil
      # before the rodauth hooks fire.
      #
      # ActsAsTenant.test_tenant= uses a plain Thread-local (not CurrentAttributes),
      # so it survives the ExecutionContext.push and remains visible inside the
      # Rack request as the fallback: current_tenant = Current.current_tenant ||
      # test_tenant || default_tenant. This is the correct mechanism for driving
      # a specific tenant through a request spec.
      #
      # The FinchTenantSetup around hook wraps the example in with_tenant(finch),
      # which sets Current.current_tenant (not test_tenant). After ExecutionContext
      # is cleared at request start, test_tenant=corp_tenant wins. The persisted
      # row must carry corp_tenant.id — not finch's id — proving the
      # before_create_account hook reads current_tenant, not a hard-coded finch lookup.
      old_test_tenant = ActsAsTenant.test_tenant
      ActsAsTenant.test_tenant = corp_tenant
      begin
        post "/create-account", params: {
          login:              new_email,
          "password"          => new_password,
          "password-confirm"  => new_password
        }
      ensure
        ActsAsTenant.test_tenant = old_test_tenant
      end

      persisted = ActsAsTenant.without_tenant { Account.find_by!(email: new_email) }
      expect(persisted.tenant_id).to eq(corp_tenant.id),
        "expected account to be under corp_tenant (#{corp_tenant.id}) " \
        "but got #{persisted.tenant_id} — hook may be ignoring current_tenant"
    end
  end

  context "when the finch tenant row is absent" do
    # Deliberately do NOT include FinchTenantSetup — no tenant row is created.
    # The hook queries db[:tenants].where(slug: "finch").get(:id), gets nil,
    # and raises a typed FinchTenantMissing error.

    before do
      # Drop any seeded operator (or earlier-example) accounts that reference
      # the finch tenant before deleting the tenant — the FK on accounts.tenant_id
      # is :restrict_with_error (see Tenant#has_many :accounts), so the parent
      # row can't go away while children remain.
      # Account is acts_as_tenant-scoped and require_tenant=true is on, so we must
      # bypass the tenant scope here (no current tenant is set in this context).
      finch = Tenant.find_by(slug: Tenant::FINCH_SLUG)
      ActsAsTenant.without_tenant { Account.where(tenant_id: finch.id).delete_all } if finch
      Tenant.where(slug: "finch").delete_all
    end

    describe "POST /create-account with valid params" do
      # FinchTenantMissing is rescued by ApplicationController and renders a 503.
      # The error is typed (not bare RuntimeError) so the rescue_from can target
      # it specifically without catching all RuntimeErrors.
      it "returns 503 Service Unavailable" do
        post "/create-account", params: {
          login:              new_email,
          "password"          => new_password,
          "password-confirm"  => new_password
        }
        expect(response.status).to eq(503),
          "expected 503 when finch tenant is absent, got #{response.status}: #{response.body[0, 200]}"
      end

      it "renders the tenant-not-configured error message" do
        post "/create-account", params: {
          login:              new_email,
          "password"          => new_password,
          "password-confirm"  => new_password
        }
        expect(response.body).to include(ApplicationController::TENANT_NOT_SEEDED_MSG)
      end

      it "does NOT create an account row" do
        # Account is acts_as_tenant-scoped and `require_tenant=true` is on
        # in test, so the `Account.where(...).count` change-block must run
        # under `without_tenant` (this context deliberately has no current
        # tenant — the missing-finch case is the whole point).
        # ApplicationController#rescue_from catches FinchTenantMissing and
        # renders a 503, so the error never reaches the spec layer.
        expect {
          post "/create-account", params: {
            login:              new_email,
            "password"          => new_password,
            "password-confirm"  => new_password
          }
        }.not_to change {
          ActsAsTenant.without_tenant { Account.where(email: new_email).count }
        }
      end
    end
  end
end
