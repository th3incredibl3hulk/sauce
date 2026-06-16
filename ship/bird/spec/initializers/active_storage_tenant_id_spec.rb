# frozen_string_literal: true

require "rails_helper"

# Guards the two correctness assumptions in config/initializers/active_storage_tenant_id.rb.
#
# ActiveStorage::PostgreSQL::File must be an ActiveRecord model so that
# `before_validation` registers an AR callback rather than silently defining a
# method or raising NoMethodError. If a future gem upgrade changes the class
# hierarchy, this spec will fail loudly.
#
# ActiveStorage::VariantRecord#assign_tenant_from_acts_as_tenant must
# tolerate a nil blob (RLS-hidden or deleted) without raising NoMethodError.
RSpec.describe "active_storage_tenant_id initializer" do # rubocop:disable RSpec/DescribeClass
  # ActiveStorage::PostgreSQL::File class hierarchy
  #
  # Verified against active_storage-postgresql 0.3.1:
  #   lib/active_storage/postgresql/file.rb:1
  #   class ActiveStorage::PostgreSQL::File < ActiveRecord::Base
  #
  # This guard catches a future gem upgrade that rewrites File as a plain Ruby
  # class, which would make the before_validation call a no-op or raise.
  describe "ActiveStorage::PostgreSQL::File" do
    it "is an ActiveRecord::Base subclass (before_validation is a valid AR callback)" do
      expect(ActiveStorage::PostgreSQL::File.ancestors).to include(ActiveRecord::Base)
    end

    it "responds to before_validation as an AR class-level callback registrar" do
      # AR models inherit before_validation from ActiveModel::Validations::Callbacks
      # via ActiveRecord::Base. Confirm the method exists and is not an ad-hoc
      # instance method accidentally defined on the plain class.
      expect(ActiveStorage::PostgreSQL::File).to respond_to(:before_validation)
      expect(ActiveStorage::PostgreSQL::File.method(:before_validation).owner)
        .to eq(ActiveModel::Validations::Callbacks::ClassMethods)
    end
  end

  # variant_record stamper nil-blob guard
  #
  # When the GUC is set to tenant Y but the source blob was written under
  # tenant X, RLS hides the blob row. Calling `record.blob` returns nil (or
  # raises RecordNotFound depending on the Rails version / query path).
  # The stamper must not raise and must fall through to the resolution chain.
  describe "ActiveStorage::VariantRecord#assign_tenant_from_acts_as_tenant" do
    # Use find_or_create_by! so the spec is self-contained — it does not
    # require the finch tenant to be pre-seeded by db:seed.
    let(:tenant) do
      Tenant.find_or_create_by!(slug: Tenant::FINCH_SLUG) do |t|
        t.name = "Finch"
      end
    end

    it "does not raise when blob is nil" do
      ActsAsTenant.with_tenant(tenant) do
        variant = ActiveStorage::VariantRecord.new

        # Stub blob to simulate an RLS-hidden row returning nil
        allow(variant).to receive(:blob).and_return(nil)

        expect { variant.assign_tenant_from_acts_as_tenant }.not_to raise_error
      end
    end

    # Real-world failure mode: a `belongs_to` AR association returns nil
    # (it does NOT raise) when the referenced row is hidden by RLS. Seed a
    # blob under tenant A, switch the connection's GUC to tenant B, and
    # confirm that calling `.blob` on a VariantRecord whose `blob_id` points
    # to the A-tenant blob silently returns nil — so the stamper must fall
    # through to the resolution chain and stamp tenant B without raising.
    it "stamps tenant B when blob row is hidden by RLS under tenant B's GUC" do
      other_tenant = create(:tenant)
      conn = ActiveRecord::Base.connection

      # Seed a blob under tenant A. Set the GUC + ActsAsTenant scope so the
      # WITH CHECK policy accepts the INSERT and the stamper assigns tenant A.
      blob_under_a = nil
      conn.exec_query(
        "SELECT set_config('app.tenant_id', $1, false)",
        "SQL",
        [ other_tenant.id.to_s ]
      )
      ActsAsTenant.with_tenant(other_tenant) do
        blob_under_a = ActiveStorage::Blob.create!(
          key: "k-#{SecureRandom.hex}",
          filename: "x.txt",
          byte_size: 1,
          checksum: "deadbeef",
          content_type: "text/plain"
        )
      end

      # Switch the connection's GUC to tenant B. The blob row is now hidden
      # by RLS from this connection — `VariantRecord#blob` returns nil.
      conn.exec_query(
        "SELECT set_config('app.tenant_id', $1, false)",
        "SQL",
        [ tenant.id.to_s ]
      )
      # Bust the dedup cache so the next sync_tenant_guc_for_save re-issues
      # set_config rather than short-circuiting on the prior tenant value.
      conn.instance_variable_set(:@bird_guc_last_tenant_id, tenant.id.to_s)

      ActsAsTenant.with_tenant(tenant) do
        variant = ActiveStorage::VariantRecord.new(blob_id: blob_under_a.id)

        # Real behavior pin: RLS returns nil, it does not raise.
        expect(variant.blob).to be_nil

        expect { variant.assign_tenant_from_acts_as_tenant }.not_to raise_error
        expect(variant[:tenant_id]).to eq(tenant.id)
      end
    end

    it "falls back to the resolution chain when blob is nil" do
      ActsAsTenant.with_tenant(tenant) do
        variant = ActiveStorage::VariantRecord.new
        allow(variant).to receive(:blob).and_return(nil)

        variant.assign_tenant_from_acts_as_tenant

        # With a live ActsAsTenant tenant, tenant_id is stamped from the chain
        expect(variant[:tenant_id]).to eq(tenant.id)
      end
    end
  end

  # Pin that the ActiveStorage::PostgreSQL::File before_validation callback
  # is registered AND actually stamps tenant_id from the resolution chain.
  # Without this, a future refactor could drop the `if defined?(...)` block
  # and the spec suite wouldn't notice — INSERTs would then start failing
  # the RLS WITH CHECK policy in production.
  describe "ActiveStorage::PostgreSQL::File#assign_tenant_from_acts_as_tenant" do
    let(:tenant) do
      Tenant.find_or_create_by!(slug: Tenant::FINCH_SLUG) do |t|
        t.name = "Finch"
      end
    end

    it "stamps tenant_id from ActsAsTenant.current_tenant on before_validation" do
      ActsAsTenant.with_tenant(tenant) do
        # oid: 0 sidesteps the column default (`lo_creat`), which would
        # actually allocate a Postgres large object. We only need the
        # in-memory record to drive the before_validation callback chain.
        file = ActiveStorage::PostgreSQL::File.new(
          key: "k-#{SecureRandom.hex}",
          oid: 0
        )

        # Calling valid? triggers before_validation callbacks, which is
        # where the stamper is registered (on: :create).
        file.valid?

        expect(file[:tenant_id]).to eq(tenant.id)
      end
    end
  end
end
