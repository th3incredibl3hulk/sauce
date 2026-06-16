# frozen_string_literal: true

require "rails_helper"
require "rake"

# Rake spec for tenants:create task.
#
# Mirrors spec/tasks/db_seed_spec.rb shape:
#   - Rails.application.load_tasks in before(:all)
#   - Rake::Task['tenants:create'].reenable between examples
#   - ActsAsTenant.without_tenant wrapping so model queries don't blow up
#
# Task signature:
#   task :create, [:name, :slug, :admin_email, :admin_password] => :environment
#
# Output format (from plan):
#   Tenant new:       "Created tenant '#{slug}' (#{tenant.id})"
#   Tenant existed:   "Tenant '#{slug}' already exists (#{tenant.id})"
#   Admin new:        "Created admin account '#{email}' (#{account.id})"
#   Admin existed:    "Admin account '#{email}' already exists (#{account.id}) — no-op"
#   Error:            abort "tenants:create failed — #{e.message}"  (exits 1)
RSpec.describe "tenants:create rake task", type: :task do
  let(:task_name)    { "tenants:create" }
  let(:name)         { "Acme" }
  let(:slug)         { "acme-#{SecureRandom.hex(4)}" }
  let(:admin_email)  { "admin-#{SecureRandom.hex(4)}@acme.test" }
  let(:admin_pw)     { "twelve-chars!!" }

  before do
    Rails.application.load_tasks if Rake::Task.tasks.empty?
    Rake::Task[task_name].reenable if Rake::Task.task_defined?(task_name)
  end

  around do |example|
    ActsAsTenant.without_tenant { example.run }
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Created both — first invocation
  # ──────────────────────────────────────────────────────────────────────────
  describe "first invocation — creates tenant and admin" do
    it "prints 'Created tenant' and 'Created admin account' with UUIDs" do
      expect {
        Rake::Task[task_name].invoke(name, slug, admin_email, admin_pw)
      }.to output(
        /Created tenant '#{Regexp.escape(slug)}' \([0-9a-f-]{36}\)\nCreated admin account '#{Regexp.escape(admin_email)}' \(\d+\)/
      ).to_stdout
    end

    it "creates a Tenant row" do
      expect {
        Rake::Task[task_name].invoke(name, slug, admin_email, admin_pw)
      }.to change { Tenant.where(slug: slug).count }.from(0).to(1)
    end

    it "creates an Account row" do
      expect {
        Rake::Task[task_name].invoke(name, slug, admin_email, admin_pw)
      }.to change { Account.where(email: admin_email).count }.from(0).to(1)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Both existed — second invocation is a pure no-op
  # ──────────────────────────────────────────────────────────────────────────
  describe "second invocation — both already exist" do
    before do
      Rake::Task[task_name].invoke(name, slug, admin_email, admin_pw)
      Rake::Task[task_name].reenable
    end

    it "prints 'already exists' messages for tenant and admin" do
      expect {
        Rake::Task[task_name].invoke(name, slug, admin_email, admin_pw)
      }.to output(
        /Tenant '#{Regexp.escape(slug)}' already exists \([0-9a-f-]{36}\)\nAdmin account '#{Regexp.escape(admin_email)}' already exists \(\d+\) — no-op/
      ).to_stdout
    end

    it "does not create a second Tenant row" do
      expect {
        Rake::Task[task_name].invoke(name, slug, admin_email, admin_pw)
      }.not_to change { Tenant.where(slug: slug).count }
    end

    it "does not create a second Account row" do
      expect {
        Rake::Task[task_name].invoke(name, slug, admin_email, admin_pw)
      }.not_to change { Account.where(email: admin_email).count }
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Tenant existed, new admin
  # ──────────────────────────────────────────────────────────────────────────
  describe "tenant existed but new admin email" do
    let(:second_email) { "other-#{SecureRandom.hex(4)}@acme.test" }
    let(:second_pw)    { "another-twelve!!" }

    before do
      Rake::Task[task_name].invoke(name, slug, admin_email, admin_pw)
      Rake::Task[task_name].reenable
    end

    it "prints 'already exists' for tenant and 'Created admin account' for the new email" do
      expect {
        Rake::Task[task_name].invoke(name, slug, second_email, second_pw)
      }.to output(
        /Tenant '#{Regexp.escape(slug)}' already exists \([0-9a-f-]{36}\)\nCreated admin account '#{Regexp.escape(second_email)}' \(\d+\)/
      ).to_stdout
    end

    it "creates the new Account row without creating a second Tenant" do
      tenant_count_before = Tenant.where(slug: slug).count
      expect {
        Rake::Task[task_name].invoke(name, slug, second_email, second_pw)
      }.to change { Account.where(email: second_email).count }.from(0).to(1)
      expect(Tenant.where(slug: slug).count).to eq(tenant_count_before)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Invalid input — bad slug aborts (exit 1)
  # ──────────────────────────────────────────────────────────────────────────
  describe "invalid slug — task aborts" do
    it "raises SystemExit" do
      expect {
        Rake::Task[task_name].invoke(name, "BAD_SLUG", admin_email, admin_pw)
      }.to raise_error(SystemExit)
    end

    it "writes 'tenants:create failed' to stderr before aborting" do
      expect {
        begin
          Rake::Task[task_name].invoke(name, "BAD_SLUG", admin_email, admin_pw)
        rescue SystemExit
          # expected — abort raises SystemExit after printing to stderr
        end
      }.to output(/tenants:create failed/).to_stderr
    end

    it "does not create any Tenant row" do
      expect {
        begin
          Rake::Task[task_name].invoke(name, "BAD_SLUG", admin_email, admin_pw)
        rescue SystemExit
          # expected — abort raises SystemExit
        end
      }.not_to change { Tenant.where(slug: "BAD_SLUG").count }
    end

    it "does not create any Account row" do
      expect {
        begin
          Rake::Task[task_name].invoke(name, "BAD_SLUG", admin_email, admin_pw)
        rescue SystemExit
          # expected — abort raises SystemExit
        end
      }.not_to change { Account.where(email: admin_email).count }
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Cross-tenant email collision — task must abort with clear message
  # ──────────────────────────────────────────────────────────────────────────
  context "when admin email is already taken in another tenant" do
    let(:other_tenant) { Tenant.create!(name: "Other Corp", slug: "other-corp-#{SecureRandom.hex(4)}") }
    let(:taken_email)  { "taken-task-#{SecureRandom.hex(4)}@example.com" }
    let(:new_slug)     { "new-co-#{SecureRandom.hex(4)}" }

    before do
      ActsAsTenant.with_tenant(other_tenant) do
        acct = Account.new(email: taken_email, role: :admin, status: :verified)
        acct.password = "twelve-chars!!"
        acct.save!
      end
    end

    it "raises SystemExit" do
      expect {
        Rake::Task[task_name].invoke("New Co", new_slug, taken_email, "twelve-chars!!")
      }.to raise_error(SystemExit)
    end

    it "writes a message mentioning 'another tenant' to stderr" do
      expect {
        begin
          Rake::Task[task_name].invoke("New Co", new_slug, taken_email, "twelve-chars!!")
        rescue SystemExit
          # expected
        end
      }.to output(/another tenant/i).to_stderr
    end

    it "does not create a new tenant row" do
      begin
        Rake::Task[task_name].invoke("New Co", new_slug, taken_email, "twelve-chars!!")
      rescue SystemExit
        # expected
      end
      expect(Tenant.where(slug: new_slug).count).to eq(0)
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Blank argument validation — task must abort before calling service
  # ──────────────────────────────────────────────────────────────────────────
  describe "blank argument validation" do
    context "when name is blank" do
      it "raises SystemExit" do
        expect {
          Rake::Task[task_name].invoke("", slug, admin_email, admin_pw)
        }.to raise_error(SystemExit)
      end

      it "writes a message mentioning name or blank to stderr" do
        expect {
          begin
            Rake::Task[task_name].invoke("", slug, admin_email, admin_pw)
          rescue SystemExit
            # expected
          end
        }.to output(/name|blank/i).to_stderr
      end
    end

    context "when admin_email is blank" do
      it "raises SystemExit" do
        expect {
          Rake::Task[task_name].invoke(name, slug, "", admin_pw)
        }.to raise_error(SystemExit)
      end

      it "writes a message mentioning email or blank to stderr" do
        expect {
          begin
            Rake::Task[task_name].invoke(name, slug, "", admin_pw)
          rescue SystemExit
            # expected
          end
        }.to output(/email|blank/i).to_stderr
      end
    end

    context "when admin_password is blank" do
      it "raises SystemExit" do
        expect {
          Rake::Task[task_name].invoke(name, slug, admin_email, "")
        }.to raise_error(SystemExit)
      end

      it "writes a message mentioning password or blank to stderr" do
        expect {
          begin
            Rake::Task[task_name].invoke(name, slug, admin_email, "")
          rescue SystemExit
            # expected
          end
        }.to output(/password|blank/i).to_stderr
      end
    end

    context "when slug is blank" do
      it "raises SystemExit" do
        expect {
          Rake::Task[task_name].invoke(name, "", admin_email, admin_pw)
        }.to raise_error(SystemExit)
      end

      it "writes a message mentioning slug or blank to stderr" do
        expect {
          begin
            Rake::Task[task_name].invoke(name, "", admin_email, admin_pw)
          rescue SystemExit
            # expected
          end
        }.to output(/slug|blank/i).to_stderr
      end
    end
  end

  # ──────────────────────────────────────────────────────────────────────────
  # Format/length validation — invalid email and short password
  # ──────────────────────────────────────────────────────────────────────────
  describe "format and length validation" do
    context "when admin_email is not a valid email format" do
      it "raises SystemExit" do
        expect {
          Rake::Task[task_name].invoke(name, slug, "not-an-email", admin_pw)
        }.to raise_error(SystemExit)
      end

      it "writes a message mentioning email to stderr" do
        expect {
          begin
            Rake::Task[task_name].invoke(name, slug, "not-an-email", admin_pw)
          rescue SystemExit
            # expected
          end
        }.to output(/email/i).to_stderr
      end
    end

    context "when admin_password is too short (< 12 characters)" do
      it "raises SystemExit" do
        expect {
          Rake::Task[task_name].invoke(name, slug, admin_email, "short")
        }.to raise_error(SystemExit)
      end

      it "writes a message mentioning password or short to stderr" do
        expect {
          begin
            Rake::Task[task_name].invoke(name, slug, admin_email, "short")
          rescue SystemExit
            # expected
          end
        }.to output(/password|short/i).to_stderr
      end
    end
  end
end
