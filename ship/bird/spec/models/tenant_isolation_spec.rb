# frozen_string_literal: true

require "rails_helper"

# Tenant isolation via Postgres Row-Level Security.
#
# This spec defines the contract that GREEN must satisfy:
#
#   1. Each protected table has RLS enabled AND forced (`FORCE ROW LEVEL SECURITY`),
#      so even the table owner is subject to the policy.
#   2. The policy uses `current_setting('app.tenant_id', true)::uuid` as the
#      tenant scope. Reads return only rows whose tenant_id matches the GUC;
#      writes are rejected (WITH CHECK) when the row's tenant_id does not match.
#   3. When the GUC is unset / empty, no rows are visible — i.e. the policy
#      fails closed.
#   4. The set of protected tables is enumerated explicitly in this file so
#      that adding RLS to a new table without updating the constant — or
#      removing it inadvertently — is caught here rather than in production.
#
# Why this fails right now (RED):
#   - No migration has enabled rowsecurity on `source_documents`.
#   - `source_extractions` does not yet have a `tenant_id` column at all.
#   - No connection-level GUC plumbing sets `app.tenant_id` per request.
#
# How GREEN will make it pass:
#   - Migration adds `tenant_id` (uuid, not null, FK→tenants) to
#     `source_extractions` and backfills from the parent source_document.
#   - Migration enables and FORCES RLS on both tables and creates a
#     USING + WITH CHECK policy keyed on the GUC.
#   - Connection middleware / around-block sets `app.tenant_id` per request.

# Source of truth for which tables RLS protects and which column is the
# tenant key. The enumeration regression guard at the bottom asserts the
# database matches this exactly. ADD/REMOVE entries here when (and only
# when) you intentionally change RLS coverage.
#
# Named SPEC_RLS_PROTECTED_TABLES (not RLS_PROTECTED_TABLES) to avoid
# colliding with the Array constant of the same base name in
# lib/tasks/db_rls.rake — both would land on Object and whichever loads
# second silently changes the type.
SPEC_RLS_PROTECTED_TABLES = {
  source_documents:           :tenant_id,
  source_extractions:         :tenant_id,
  # ActiveStorage tables hold uploaded file metadata (attachments) and
  # content (blobs). Without RLS + tenant_id, a connection scoped to
  # tenant B can read tenant A's blobs and file bytes via service_url.
  active_storage_blobs:       :tenant_id,
  active_storage_attachments: :tenant_id,
  # The schema has two more AS-related tables that
  # also leak cross-tenant without RLS:
  #
  #   - active_storage_postgresql_files: holds the actual file bytes as
  #     Postgres large objects (oid). A tenant-B connection can read
  #     tenant A's bytes directly via lo_get(oid) or by SELECTing the row
  #     and dereferencing the oid. This is the most severe leak of the
  #     four AS tables.
  #   - active_storage_variant_records: derived image variants. Metadata
  #     leak (variation_digest links back to a blob_id you can correlate
  #     with attachments), so still cross-tenant disclosure.
  #
  # Both follow the blob pattern: denormalized tenant_id column (uuid,
  # not null, FK→tenants), backfilled by joining to active_storage_blobs
  # (variant_records via blob_id, postgresql_files via key), USING +
  # WITH CHECK policy keyed on app.tenant_id GUC.
  active_storage_postgresql_files: :tenant_id,
  active_storage_variant_records:  :tenant_id,
  # invites: tenant-admin-issued teammate invitations. Without RLS a
  # connection scoped to tenant B could SELECT tenant A's invite rows
  # (exposing pending invitees' emails + token digests) or INSERT a row
  # claiming tenant A's id. The migration that adds the table must enable
  # + FORCE RLS with USING + WITH CHECK keyed on app.tenant_id.
  invites: :tenant_id
}.freeze

RSpec.describe "Tenant isolation via RLS", type: :model do
  # The transactional wrapper would roll back our SET / RESET commands
  # and confound the per-example GUC state. Each example cleans up by hand.
  self.use_transactional_tests = false

  # Cached connection — every assertion goes through here so RLS evaluates
  # at the DB layer (raw SQL), not via AR scopes that could mask a regression.
  let(:conn) { ActiveRecord::Base.connection }

  let!(:tenant_a) { create(:tenant) }
  let!(:tenant_b) { create(:tenant) }

  # Reset GUC + nuke any rows we created. Runs even if an example raises so
  # leaked GUC state can't poison the next example. We RESET unconditionally
  # because PG raises if you RESET an unknown GUC inside a session that has
  # never SET it — `set_config(..., '', false)` is the safe equivalent.
  after do
    begin
      conn.exec_query("SELECT set_config('app.tenant_id', '', false)")
    rescue ActiveRecord::StatementInvalid => e
      Rails.logger.warn("Failed to clear app.tenant_id GUC: #{e.message}")
    rescue PG::Error => e
      Rails.logger.warn("Database error while clearing app.tenant_id GUC: #{e.message}")
    end

    [ :source_extractions, :source_documents ].each do |t|
      begin
        conn.exec_query("DELETE FROM #{t}")
      rescue ActiveRecord::StatementInvalid => e
        Rails.logger.warn("Failed to delete from #{t}: #{e.message}")
      rescue PG::Error => e
        Rails.logger.warn("Database error while deleting from #{t}: #{e.message}")
      end
    end

    begin
      Tenant.unscoped.where(id: [ tenant_a.id, tenant_b.id ]).delete_all
    rescue ActiveRecord::StatementInvalid => e
      Rails.logger.warn("Failed to delete tenants: #{e.message}")
    rescue PG::Error => e
      Rails.logger.warn("Database error while deleting tenants: #{e.message}")
    end
  end

  # Helper — sets the GUC for the current session via parameterized query
  # (string interpolation here would be a SQL-injection foot-gun and breaks
  # for empty strings on some PG versions).
  def set_tenant(tid)
    conn.exec_query(
      "SELECT set_config('app.tenant_id', $1, false)",
      "SQL",
      [ tid.to_s ]
    )
  end

  def unset_tenant
    conn.exec_query("SELECT set_config('app.tenant_id', '', false)")
  end

  # Insert a source_document for the given tenant via raw SQL — we bypass
  # the AR model so seeding doesn't itself trip an RLS WITH CHECK before
  # the GUC is positioned where the assertion needs it.
  def insert_source_document(tenant_id:)
    id = SecureRandom.uuid
    conn.exec_query(<<~SQL, "SQL", [ id, tenant_id, SecureRandom.uuid ])
      INSERT INTO source_documents
        (id, tenant_id, project_id, filename, relative_path, mime_type,
         byte_size, status, created_at, updated_at)
      VALUES
        ($1, $2, $3, 'r.md', 'r.md', 'text/markdown', 10, 'pending', now(), now())
    SQL
    id
  end

  describe "read isolation" do
    it "hides tenant A's source_documents when GUC names tenant B" do
      # Seed as a superuser-equivalent: set GUC to A so the WITH CHECK
      # passes, insert, then switch GUC to B and observe zero visibility.
      set_tenant(tenant_a.id)
      insert_source_document(tenant_id: tenant_a.id)

      set_tenant(tenant_b.id)
      visible = conn.select_value("SELECT COUNT(*) FROM source_documents").to_i

      expect(visible).to eq(0),
        "expected RLS to hide tenant A's rows from tenant B, got #{visible}"
    end
  end

  describe "read visibility" do
    it "shows tenant A's own source_documents (and only its own) when GUC names tenant A" do
      # Seed under each tenant by toggling the GUC. We then assert tenant A
      # sees exactly 2 rows AND that rowsecurity is enabled — without the
      # rowsecurity check, this example would pass trivially (both rows would
      # be visible to anyone), so checking rowsecurity confirms the policy
      # is actually enforced.
      set_tenant(tenant_a.id)
      insert_source_document(tenant_id: tenant_a.id)
      insert_source_document(tenant_id: tenant_a.id)

      set_tenant(tenant_b.id)
      insert_source_document(tenant_id: tenant_b.id)

      set_tenant(tenant_a.id)
      visible = conn.select_value("SELECT COUNT(*) FROM source_documents").to_i

      expect(visible).to eq(2),
        "expected tenant A to see its own 2 rows (and not tenant B's row), got #{visible}"

      # Independent confirmation that the visibility above is enforced by
      # RLS, not by accident of an empty table or unscoped query.
      rls_on = conn.select_value(<<~SQL)
        SELECT relrowsecurity FROM pg_class
        WHERE relname = 'source_documents'
          AND relnamespace = (SELECT oid FROM pg_namespace WHERE nspname = 'public')
      SQL
      expect(rls_on).to be(true),
        "source_documents must have rowsecurity enabled for this assertion to be meaningful"
    end
  end

  describe "write isolation (WITH CHECK)" do
    it "rejects an INSERT into source_documents whose tenant_id does not match the GUC" do
      set_tenant(tenant_a.id)

      expect {
        # Mismatch on purpose: GUC says A, payload says B.
        conn.exec_query(<<~SQL, "SQL", [ SecureRandom.uuid, tenant_b.id, SecureRandom.uuid ])
          INSERT INTO source_documents
            (id, tenant_id, project_id, filename, relative_path, mime_type,
             byte_size, status, created_at, updated_at)
          VALUES
            ($1, $2, $3, 'x.md', 'x.md', 'text/markdown', 10, 'pending', now(), now())
        SQL
      }.to raise_error(ActiveRecord::StatementInvalid, /row-level security/i)
    end

    it "rejects an INSERT into source_extractions whose tenant_id does not match the GUC" do
      set_tenant(tenant_a.id)
      doc_id = insert_source_document(tenant_id: tenant_a.id)

      expect {
        # GUC says A, row claims to belong to B.
        conn.exec_query(<<~SQL, "SQL", [ SecureRandom.uuid, doc_id, tenant_b.id ])
          INSERT INTO source_extractions
            (id, source_document_id, tenant_id, extractor_version, status,
             note_count, created_at, updated_at)
          VALUES
            ($1, $2, $3, 'finch-extractor:test:1.0.0', 'pending', 0, now(), now())
        SQL
      }.to raise_error(ActiveRecord::StatementInvalid, /row-level security/i)
    end
  end

  describe "unset GUC denies reads (fail-closed)" do
    it "returns zero rows from source_documents when app.tenant_id is empty" do
      # Seed a row under tenant A so there is something to potentially leak.
      set_tenant(tenant_a.id)
      insert_source_document(tenant_id: tenant_a.id)

      unset_tenant

      visible = conn.select_value("SELECT COUNT(*) FROM source_documents").to_i
      expect(visible).to eq(0),
        "expected fail-closed behavior with unset GUC, leaked #{visible} rows"
    end

    it "returns zero rows from source_extractions when app.tenant_id is empty" do
      # Seed a parent + extraction under tenant A (raw SQL, GUC=A so any
      # WITH CHECK policy passes). The source_extractions table must have a
      # tenant_id column populated from the parent doc for this to succeed.
      set_tenant(tenant_a.id)
      doc_id = insert_source_document(tenant_id: tenant_a.id)
      conn.exec_query(<<~SQL, "SQL", [ SecureRandom.uuid, doc_id, tenant_a.id ])
        INSERT INTO source_extractions
          (id, source_document_id, tenant_id, extractor_version, status,
           note_count, created_at, updated_at)
        VALUES
          ($1, $2, $3, 'finch-extractor:test:1.0.0', 'pending', 0, now(), now())
      SQL

      unset_tenant

      visible = conn.select_value("SELECT COUNT(*) FROM source_extractions").to_i
      expect(visible).to eq(0),
        "expected fail-closed behavior with unset GUC on source_extractions, leaked #{visible} rows"
    end
  end

  describe "Active Storage RLS isolation" do
    # ActiveStorage tables currently have no RLS policy and no tenant_id
    # column, so file content uploaded by tenant A is readable by a
    # connection scoped to tenant B.
    #
    # These examples are RED until GREEN:
    #   - adds tenant_id (uuid, not null, FK→tenants) to active_storage_blobs
    #     and active_storage_attachments
    #   - enables + FORCEs RLS on both, with USING + WITH CHECK keyed on
    #     current_setting('app.tenant_id', true)::uuid
    #   - wires the upload path so the GUC is set to the owning tenant when
    #     ActiveStorage rows are created (so WITH CHECK passes on attach)

    # Active-Storage-aware after-block: tear down any blobs/attachments we
    # leaked alongside the source_documents/extractions cleanup. We DELETE
    # per-tenant so that FORCE RLS (once it lands) doesn't hide rows that
    # belong to the other tenant and leave them behind as cross-example
    # pollution. Iterating over both tenant IDs ensures every row is visible
    # under the GUC that governs it when the DELETE runs.
    # The outer `after` block handles GUC reset and tenant cleanup.
    after do
      [ tenant_a.id, tenant_b.id ].each do |tid|
        begin
          conn.exec_query("SELECT set_config('app.tenant_id', $1, false)", "SQL", [ tid.to_s ])
          conn.exec_query("DELETE FROM active_storage_attachments")
          conn.exec_query("DELETE FROM active_storage_blobs")
        rescue ActiveRecord::StatementInvalid => e
          Rails.logger.warn("Failed to delete active storage rows for tenant #{tid}: #{e.message}")
        rescue PG::Error => e
          Rails.logger.warn("Database error while deleting active storage rows for tenant #{tid}: #{e.message}")
        end
      end
    end

    it "hides tenant A's active_storage_blobs from a connection scoped to tenant B" do
      # Seed under tenant A: create a source_document with an attached file.
      # The :with_file trait calls file.attach which inserts both an
      # active_storage_blobs row and an active_storage_attachments row.
      set_tenant(tenant_a.id)
      ActsAsTenant.with_tenant(tenant_a) do
        create(:source_document, :with_file, tenant_id: tenant_a.id)
      end

      # Switch to tenant B's GUC and observe — the blob row must not leak.
      set_tenant(tenant_b.id)
      visible = conn.select_value("SELECT COUNT(*) FROM active_storage_blobs").to_i

      expect(visible).to eq(0),
        "expected RLS to hide tenant A's active_storage_blobs from tenant B, leaked #{visible} rows"
    end

    it "hides tenant A's active_storage_attachments from a connection scoped to tenant B" do
      set_tenant(tenant_a.id)
      ActsAsTenant.with_tenant(tenant_a) do
        create(:source_document, :with_file, tenant_id: tenant_a.id)
      end

      set_tenant(tenant_b.id)
      visible = conn.select_value("SELECT COUNT(*) FROM active_storage_attachments").to_i

      expect(visible).to eq(0),
        "expected RLS to hide tenant A's active_storage_attachments from tenant B, leaked #{visible} rows"
    end

    it "returns zero active_storage_blobs when app.tenant_id is empty (fail-closed)" do
      set_tenant(tenant_a.id)
      ActsAsTenant.with_tenant(tenant_a) do
        create(:source_document, :with_file, tenant_id: tenant_a.id)
      end

      unset_tenant

      visible = conn.select_value("SELECT COUNT(*) FROM active_storage_blobs").to_i
      expect(visible).to eq(0),
        "expected fail-closed behavior on active_storage_blobs with unset GUC, leaked #{visible} rows"
    end

    it "returns zero active_storage_attachments when app.tenant_id is empty (fail-closed)" do
      set_tenant(tenant_a.id)
      ActsAsTenant.with_tenant(tenant_a) do
        create(:source_document, :with_file, tenant_id: tenant_a.id)
      end

      unset_tenant

      visible = conn.select_value("SELECT COUNT(*) FROM active_storage_attachments").to_i
      expect(visible).to eq(0),
        "expected fail-closed behavior on active_storage_attachments with unset GUC, leaked #{visible} rows"
    end

    it "rejects an INSERT into active_storage_blobs whose tenant_id does not match the GUC" do
      # Symmetric with the source_documents/source_extractions WITH CHECK
      # tests: prove the AS policy rejects writes with a mismatched tenant,
      # not just hides reads. Without WITH CHECK in the policy, a connection
      # scoped to tenant A could inject a row claiming tenant B; tenant B
      # would then see a phantom blob via the USING clause.
      #
      # AS internal tables use bigint PKs (see InstallActiveStorage), so we
      # let the sequence assign id rather than supplying a uuid.
      set_tenant(tenant_a.id)

      expect {
        conn.exec_query(<<~SQL, "SQL", [ "k-#{SecureRandom.hex(8)}", tenant_b.id ])
          INSERT INTO active_storage_blobs
            (key, filename, content_type, byte_size, checksum, service_name,
             tenant_id, created_at)
          VALUES
            ($1, 'x.md', 'text/markdown', 10, 'deadbeef', 'test',
             $2, now())
        SQL
      }.to raise_error(ActiveRecord::StatementInvalid, /row-level security/i)
    end

    it "rejects an INSERT into active_storage_attachments whose tenant_id does not match the GUC" do
      set_tenant(tenant_a.id)

      # Seed a blob under tenant A so the FK target exists. Returning id
      # because AS uses bigint sequence-assigned PKs.
      blob_id = conn.select_value(<<~SQL)
        INSERT INTO active_storage_blobs
          (key, filename, content_type, byte_size, checksum, service_name,
           tenant_id, created_at)
        VALUES
          ('k-#{SecureRandom.hex(8)}', 'x.md', 'text/markdown', 10, 'deadbeef', 'test',
           '#{tenant_a.id}', now())
        RETURNING id
      SQL

      expect {
        # GUC says A, attachment row claims B. record_id is varchar so the
        # uuid-shaped string is fine.
        conn.exec_query(<<~SQL, "SQL", [ blob_id, SecureRandom.uuid, tenant_b.id ])
          INSERT INTO active_storage_attachments
            (name, record_type, record_id, blob_id, tenant_id, created_at)
          VALUES
            ('file', 'SourceDocument', $2, $1, $3, now())
        SQL
      }.to raise_error(ActiveRecord::StatementInvalid, /row-level security/i)
    end

    it "shows tenant A's own active_storage_blobs (and only its own) when GUC names tenant A" do
      # Seed one blob under each tenant to confirm RLS is filtering by
      # tenant_id rather than just hiding everything from everyone.
      set_tenant(tenant_a.id)
      ActsAsTenant.with_tenant(tenant_a) do
        create(:source_document, :with_file, tenant_id: tenant_a.id)
      end

      set_tenant(tenant_b.id)
      ActsAsTenant.with_tenant(tenant_b) do
        create(:source_document, :with_file, tenant_id: tenant_b.id)
      end

      set_tenant(tenant_a.id)
      visible = conn.select_value("SELECT COUNT(*) FROM active_storage_blobs").to_i

      expect(visible).to eq(1),
        "expected tenant A to see exactly its own 1 blob (not tenant B's), got #{visible}"
    end
  end

  # Completes Active-Storage RLS coverage for the two tables omitted by
  # the initial RLS work — postgresql_files (file content; the most
  # severe leak) and variant_records (derived variant metadata).
  #
  # GREEN will:
  #   - add tenant_id (uuid not null, FK→tenants) to both tables
  #   - backfill: variant_records.tenant_id ← blobs.tenant_id via blob_id;
  #     postgresql_files.tenant_id ← blobs.tenant_id via key (same key
  #     namespace as active_storage_blobs.key)
  #   - enable + FORCE RLS on both, with USING and WITH CHECK keyed on
  #     current_setting('app.tenant_id', true)::uuid
  describe "Active Storage RLS isolation (postgresql_files + variant_records)" do
    # Tear down per tenant under that tenant's GUC, mirroring the blobs/
    # attachments cleanup above — FORCE RLS will otherwise hide rows in
    # the wrong direction and leak cross-example state. We also drop the
    # parent rows in blobs/attachments because variant_records.blob_id
    # FKs to active_storage_blobs.
    after do
      [ tenant_a.id, tenant_b.id ].each do |tid|
        begin
          conn.exec_query("SELECT set_config('app.tenant_id', $1, false)", "SQL", [ tid.to_s ])
          conn.exec_query("DELETE FROM active_storage_variant_records")
          conn.exec_query("DELETE FROM active_storage_postgresql_files")
          conn.exec_query("DELETE FROM active_storage_attachments")
          conn.exec_query("DELETE FROM active_storage_blobs")
        rescue ActiveRecord::StatementInvalid => e
          Rails.logger.warn("Failed to clean AS extra tables for tenant #{tid}: #{e.message}")
        rescue PG::Error => e
          Rails.logger.warn("DB error cleaning AS extra tables for tenant #{tid}: #{e.message}")
        end
      end
    end

    # Helper — insert a blob row directly (bypassing AR) under a chosen
    # tenant_id. Returns [id, key] so callers can stitch up the
    # postgresql_files row via the shared `key` namespace.
    def insert_blob(tenant_id:)
      key = "k-#{SecureRandom.hex(8)}"
      id = conn.select_value(<<~SQL)
        INSERT INTO active_storage_blobs
          (key, filename, content_type, byte_size, checksum, service_name,
           tenant_id, created_at)
        VALUES
          ('#{key}', 'r.bin', 'application/octet-stream', 4, 'deadbeef',
           'test', '#{tenant_id}', now())
        RETURNING id
      SQL
      [ id, key ]
    end

    # ---------- active_storage_postgresql_files ----------

    it "hides tenant A's active_storage_postgresql_files from a connection scoped to tenant B" do
      # Seed under tenant A: a blob plus its postgresql_files row (the
      # `oid` field would point to a real large object in production —
      # for the spec we just need a row with the right tenant_id and key
      # to prove cross-tenant SELECT visibility is blocked.)
      set_tenant(tenant_a.id)
      _blob_id, key = insert_blob(tenant_id: tenant_a.id)
      conn.exec_query(<<~SQL, "SQL", [ key, tenant_a.id ])
        INSERT INTO active_storage_postgresql_files (key, oid, tenant_id)
        VALUES ($1, 0, $2)
      SQL

      set_tenant(tenant_b.id)
      visible = conn.select_value("SELECT COUNT(*) FROM active_storage_postgresql_files").to_i

      expect(visible).to eq(0),
        "expected RLS to hide tenant A's file bytes (postgresql_files) from tenant B, leaked #{visible} rows"
    end

    it "shows tenant A's own active_storage_postgresql_files (and only its own) when GUC names tenant A" do
      # Seed one row per tenant — proves the policy is filtering by
      # tenant_id, not just hiding everything from everyone.
      set_tenant(tenant_a.id)
      _ab, key_a = insert_blob(tenant_id: tenant_a.id)
      conn.exec_query("INSERT INTO active_storage_postgresql_files (key, oid, tenant_id) VALUES ($1, 0, $2)",
                      "SQL", [ key_a, tenant_a.id ])

      set_tenant(tenant_b.id)
      _bb, key_b = insert_blob(tenant_id: tenant_b.id)
      conn.exec_query("INSERT INTO active_storage_postgresql_files (key, oid, tenant_id) VALUES ($1, 0, $2)",
                      "SQL", [ key_b, tenant_b.id ])

      set_tenant(tenant_a.id)
      visible = conn.select_value("SELECT COUNT(*) FROM active_storage_postgresql_files").to_i

      expect(visible).to eq(1),
        "expected tenant A to see exactly its own 1 postgresql_files row (not tenant B's), got #{visible}"
    end

    it "rejects an INSERT into active_storage_postgresql_files whose tenant_id does not match the GUC" do
      # GUC=A, payload claims B. Without WITH CHECK, a connection scoped to
      # tenant A could plant a row labeled tenant B and the USING clause
      # would then expose that phantom row to tenant B's connection.
      set_tenant(tenant_a.id)

      expect {
        conn.exec_query(<<~SQL, "SQL", [ "k-#{SecureRandom.hex(8)}", tenant_b.id ])
          INSERT INTO active_storage_postgresql_files (key, oid, tenant_id)
          VALUES ($1, 0, $2)
        SQL
      }.to raise_error(ActiveRecord::StatementInvalid, /row-level security/i)
    end

    it "returns zero active_storage_postgresql_files when app.tenant_id is empty (fail-closed)" do
      set_tenant(tenant_a.id)
      _ab, key_a = insert_blob(tenant_id: tenant_a.id)
      conn.exec_query("INSERT INTO active_storage_postgresql_files (key, oid, tenant_id) VALUES ($1, 0, $2)",
                      "SQL", [ key_a, tenant_a.id ])

      unset_tenant

      visible = conn.select_value("SELECT COUNT(*) FROM active_storage_postgresql_files").to_i
      expect(visible).to eq(0),
        "expected fail-closed behavior on active_storage_postgresql_files with unset GUC, leaked #{visible} rows"
    end

    # ---------- active_storage_variant_records ----------

    it "hides tenant A's active_storage_variant_records from a connection scoped to tenant B" do
      set_tenant(tenant_a.id)
      blob_id, _key = insert_blob(tenant_id: tenant_a.id)
      conn.exec_query(<<~SQL, "SQL", [ blob_id, tenant_a.id ])
        INSERT INTO active_storage_variant_records
          (blob_id, variation_digest, tenant_id)
        VALUES ($1, 'abc123', $2)
      SQL

      set_tenant(tenant_b.id)
      visible = conn.select_value("SELECT COUNT(*) FROM active_storage_variant_records").to_i

      expect(visible).to eq(0),
        "expected RLS to hide tenant A's variant_records from tenant B, leaked #{visible} rows"
    end

    it "shows tenant A's own active_storage_variant_records (and only its own) when GUC names tenant A" do
      set_tenant(tenant_a.id)
      blob_a, _ka = insert_blob(tenant_id: tenant_a.id)
      conn.exec_query(
        "INSERT INTO active_storage_variant_records (blob_id, variation_digest, tenant_id) VALUES ($1, 'va', $2)",
        "SQL", [ blob_a, tenant_a.id ]
      )

      set_tenant(tenant_b.id)
      blob_b, _kb = insert_blob(tenant_id: tenant_b.id)
      conn.exec_query(
        "INSERT INTO active_storage_variant_records (blob_id, variation_digest, tenant_id) VALUES ($1, 'vb', $2)",
        "SQL", [ blob_b, tenant_b.id ]
      )

      set_tenant(tenant_a.id)
      visible = conn.select_value("SELECT COUNT(*) FROM active_storage_variant_records").to_i

      expect(visible).to eq(1),
        "expected tenant A to see exactly its own 1 variant_record (not tenant B's), got #{visible}"
    end

    it "rejects an INSERT into active_storage_variant_records whose tenant_id does not match the GUC" do
      set_tenant(tenant_a.id)
      # FK target — a tenant-A blob. The WITH CHECK on the variant row
      # should still fire on the tenant mismatch regardless of FK validity.
      blob_id, _key = insert_blob(tenant_id: tenant_a.id)

      expect {
        conn.exec_query(<<~SQL, "SQL", [ blob_id, tenant_b.id ])
          INSERT INTO active_storage_variant_records
            (blob_id, variation_digest, tenant_id)
          VALUES ($1, 'mismatch', $2)
        SQL
      }.to raise_error(ActiveRecord::StatementInvalid, /row-level security/i)
    end

    it "returns zero active_storage_variant_records when app.tenant_id is empty (fail-closed)" do
      set_tenant(tenant_a.id)
      blob_id, _key = insert_blob(tenant_id: tenant_a.id)
      conn.exec_query(
        "INSERT INTO active_storage_variant_records (blob_id, variation_digest, tenant_id) VALUES ($1, 'fc', $2)",
        "SQL", [ blob_id, tenant_a.id ]
      )

      unset_tenant

      visible = conn.select_value("SELECT COUNT(*) FROM active_storage_variant_records").to_i
      expect(visible).to eq(0),
        "expected fail-closed behavior on active_storage_variant_records with unset GUC, leaked #{visible} rows"
    end
  end

  # Pin the invariant that auth-layer tables are *intentionally* excluded
  # from RLS. `tenants` and `accounts` are consulted before a tenant scope
  # is established (login, account lookup) so applying RLS to them would
  # deadlock authentication. If a future change accidentally enables RLS
  # on either, this guard fails loudly.
  describe "negative RLS assertion (auth-layer tables excluded)" do
    it "does not list tenants in SPEC_RLS_PROTECTED_TABLES" do
      expect(SPEC_RLS_PROTECTED_TABLES).not_to have_key(:tenants)
    end

    it "does not list accounts in SPEC_RLS_PROTECTED_TABLES" do
      expect(SPEC_RLS_PROTECTED_TABLES).not_to have_key(:accounts)
    end

    it "confirms pg_tables shows rowsecurity=false for tenants" do
      rowsec = conn.select_value(<<~SQL)
        SELECT rowsecurity FROM pg_tables
        WHERE schemaname = 'public' AND tablename = 'tenants'
      SQL
      expect(rowsec).to be(false),
        "tenants must remain RLS-free — login lookups occur before app.tenant_id is bound"
    end

    it "confirms pg_tables shows rowsecurity=false for accounts" do
      rowsec = conn.select_value(<<~SQL)
        SELECT rowsecurity FROM pg_tables
        WHERE schemaname = 'public' AND tablename = 'accounts'
      SQL
      expect(rowsec).to be(false),
        "accounts must remain RLS-free — rodauth account lookup runs before tenant scope is set"
    end
  end

  # Pin the fail-closed write semantics when the GUC is entirely unset
  # (empty string). Distinct from the "GUC mismatches row" case in `write
  # isolation (WITH CHECK)` above — this exercises the boundary where
  # current_setting('app.tenant_id', true) returns '' and the ::uuid cast
  # in the policy fails closed.
  describe "WITH CHECK denial when GUC is unset" do
    it "rejects an INSERT into source_documents when app.tenant_id is empty" do
      unset_tenant

      expect {
        ActsAsTenant.without_tenant do
          conn.exec_query(<<~SQL, "SQL", [ SecureRandom.uuid, tenant_a.id, SecureRandom.uuid ])
            INSERT INTO source_documents
              (id, tenant_id, project_id, filename, relative_path, mime_type,
               byte_size, status, created_at, updated_at)
            VALUES
              ($1, $2, $3, 'unset.md', 'unset.md', 'text/markdown', 10, 'pending', now(), now())
          SQL
        end
      }.to raise_error(ActiveRecord::StatementInvalid)
    end
  end

  describe "enumeration regression guard" do
    it "matches the set of pg_tables with rowsecurity = true exactly" do
      rows = conn.exec_query(<<~SQL).to_a
        SELECT tablename
        FROM pg_tables
        WHERE schemaname = 'public' AND rowsecurity = true
        ORDER BY tablename
      SQL

      actual   = rows.map { |r| r["tablename"].to_sym }.sort
      expected = SPEC_RLS_PROTECTED_TABLES.keys.sort

      expect(actual).to eq(expected),
        "RLS-enabled tables drifted from SPEC_RLS_PROTECTED_TABLES.\n" \
        "  expected: #{expected.inspect}\n" \
        "  actual:   #{actual.inspect}\n" \
        "If you intentionally changed RLS coverage, update " \
        "SPEC_RLS_PROTECTED_TABLES in spec/models/tenant_isolation_spec.rb."
    end

    it "confirms each protected table has FORCE ROW LEVEL SECURITY enabled" do
      # `relrowsecurity` = RLS on; `relforcerowsecurity` = FORCE (applies to
      # table owner too). Both must be true for the policy to be effective
      # against connections that happen to own the table.
      rows = conn.exec_query(<<~SQL).to_a
        SELECT c.relname AS tablename,
               c.relrowsecurity AS rls_enabled,
               c.relforcerowsecurity AS rls_forced
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname IN (#{SPEC_RLS_PROTECTED_TABLES.keys.map { |k| "'#{k}'" }.join(',')})
      SQL

      SPEC_RLS_PROTECTED_TABLES.each_key do |table|
        row = rows.find { |r| r["tablename"] == table.to_s }
        expect(row).not_to be_nil, "expected pg_class row for #{table}"
        expect(row["rls_enabled"]).to be(true),
          "#{table}: rowsecurity must be enabled"
        expect(row["rls_forced"]).to be(true),
          "#{table}: FORCE ROW LEVEL SECURITY must be enabled (so table owner is bound by policy)"
      end
    end

    it "confirms each protected table exposes the expected tenant key column" do
      SPEC_RLS_PROTECTED_TABLES.each do |table, column|
        col_exists = conn.select_value(<<~SQL).to_i.positive?
          SELECT COUNT(*)
          FROM information_schema.columns
          WHERE table_schema = 'public'
            AND table_name = '#{table}'
            AND column_name = '#{column}'
        SQL

        expect(col_exists).to be(true),
          "#{table}.#{column} is missing — RLS policy cannot key on it"
      end
    end

    # pg_policies exposes `qual` (USING clause) and `with_check` (WITH CHECK
    # clause) as separate columns. Asserting BOTH are non-null and reference
    # the tenant_id GUC catches mutations that drop either clause silently
    # (e.g. dropping WITH CHECK leaves writes unguarded — phantom inserts of
    # the wrong tenant_id would be readable by that tenant via USING). Without
    # this, only the behavioral "rejects an INSERT with mismatched tenant_id"
    # specs guard against WITH CHECK regression, and those run per-table —
    # this pinning runs over the whole SPEC_RLS_PROTECTED_TABLES set.
    it "confirms every protected table has a tenant_isolation policy with USING and WITH CHECK both keyed on app.tenant_id" do
      rows = conn.exec_query(<<~SQL).to_a
        SELECT tablename, policyname, qual, with_check
        FROM pg_policies
        WHERE schemaname = 'public'
          AND policyname = 'tenant_isolation'
          AND tablename IN (#{SPEC_RLS_PROTECTED_TABLES.keys.map { |k| "'#{k}'" }.join(',')})
      SQL

      SPEC_RLS_PROTECTED_TABLES.each_key do |table|
        row = rows.find { |r| r["tablename"] == table.to_s }
        expect(row).not_to be_nil,
          "#{table}: missing tenant_isolation policy in pg_policies"
        expect(row["qual"]).to be_present,
          "#{table}: tenant_isolation policy is missing USING clause (qual is NULL)"
        expect(row["with_check"]).to be_present,
          "#{table}: tenant_isolation policy is missing WITH CHECK clause — writes would bypass tenant guard"
        # Both clauses must reference the app.tenant_id GUC. A mutation
        # that swaps the predicate for `(true)` or a literal would pass the
        # nullness check above but silently disable isolation.
        expect(row["qual"]).to include("app.tenant_id"),
          "#{table}: USING clause does not reference app.tenant_id GUC: #{row['qual'].inspect}"
        expect(row["with_check"]).to include("app.tenant_id"),
          "#{table}: WITH CHECK clause does not reference app.tenant_id GUC: #{row['with_check'].inspect}"
      end
    end

    # Scope note: active_storage_variant_records.blob_id has a foreign key
    # to active_storage_blobs with ON DELETE RESTRICT (Rails default for AS),
    # so a blob cannot be deleted while a variant row
    # references it. That FK is the structural guarantee that prevents an
    # orphaned variant_record from outliving its tenant_id source. We do
    # not exercise a "blob deleted, variant orphaned" path here because PG
    # rejects it at the FK layer before RLS gets involved. If the FK is
    # ever weakened to ON DELETE SET NULL or removed, this comment becomes
    # stale and we need a fresh spec for that lifecycle.
    it "confirms the variant_records→blobs FK protects against orphan rows (no RLS gap by orphaning)" do
      fk_action = conn.select_value(<<~SQL)
        SELECT confdeltype
        FROM pg_constraint
        WHERE conname LIKE 'fk_rails_%'
          AND conrelid = 'public.active_storage_variant_records'::regclass
          AND confrelid = 'public.active_storage_blobs'::regclass
      SQL
      # confdeltype values: 'a' = NO ACTION, 'r' = RESTRICT, 'c' = CASCADE,
      # 'n' = SET NULL, 'd' = SET DEFAULT. Anything other than 'a' or 'r'
      # would leave the variant row alive without its blob's tenant_id and
      # bypass our RLS guarantee.
      expect(%w[a r]).to include(fk_action),
        "variant_records→blobs FK on_delete is #{fk_action.inspect}; expected NO ACTION or RESTRICT to prevent orphan rows"
    end
  end
end
