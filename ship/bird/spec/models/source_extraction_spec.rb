# frozen_string_literal: true

require "rails_helper"

# Tenant scoping deferred to follow-up per demo anonymous-principal posture.
RSpec.describe SourceExtraction, type: :model do
  let(:project_id)         { SecureRandom.uuid }
  let(:tenant)             { Tenant.first || create(:tenant) }
  let(:source_document) do
    SourceDocument.create!(
      id:             SecureRandom.uuid,
      tenant_id:      tenant.id,
      project_id:     project_id,
      filename:       "readme.md",
      relative_path:  "readme.md",
      mime_type:      "text/markdown",
      byte_size:      100,
      status:         "pending"
    )
  end
  let(:valid_attrs) do
    {
      source_document:    source_document,
      extractor_version:  "finch-extractor:claude-haiku-4-5:1.0.0",
      status:             "pending"
    }
  end

  describe "ActiveRecord identity" do
    it "is defined as a constant" do
      expect(Object.const_defined?(:SourceExtraction)).to be(true),
        "SourceExtraction model is not defined"
    end

    it "is an ApplicationRecord subclass" do
      expect(described_class.ancestors).to include(ApplicationRecord)
    end

    it "uses a UUID primary key" do
      expect(described_class.column_for_attribute(:id).sql_type_metadata.sql_type).to match(/uuid/i)
    end

    it "has a UUID source_document_id column" do
      expect(described_class.column_for_attribute(:source_document_id).sql_type_metadata.sql_type).to match(/uuid/i)
    end

    it "has a jsonb error_payload column" do
      expect(described_class.column_for_attribute(:error_payload).sql_type_metadata.sql_type).to match(/jsonb/i)
    end

    it "indexes source_document_id" do
      indexes = ActiveRecord::Base.connection.indexes(described_class.table_name)
      expect(indexes.map(&:columns)).to include([ "source_document_id" ])
    end
  end

  describe "associations" do
    it "belongs_to :source_document" do
      assoc = described_class.reflect_on_association(:source_document)
      expect(assoc).not_to be_nil
      expect(assoc.macro).to eq(:belongs_to)
    end
  end

  describe "DB-level cascade delete" do
    it "destroys the extraction when the parent SourceDocument is destroyed" do
      extraction = described_class.create!(valid_attrs)
      extraction_id = extraction.id
      source_document.destroy!
      expect { described_class.find(extraction_id) }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe "validations" do
    subject(:extraction) { described_class.new(valid_attrs) }

    context "with valid attributes" do
      it "is valid" do
        expect(extraction).to be_valid
      end
    end

    context "with the extractor_version attribute" do
      it "is required (validates presence)" do
        extraction.extractor_version = nil
        expect(extraction).not_to be_valid
        expect(extraction.errors[:extractor_version]).not_to be_empty
      end

      it "rejects empty string" do
        extraction.extractor_version = ""
        expect(extraction).not_to be_valid
        expect(extraction.errors[:extractor_version]).not_to be_empty
      end
    end

    context "with the status attribute" do
      %w[pending running completed failed skipped].each do |allowed|
        it "accepts status: #{allowed.inspect}" do
          extraction.status = allowed
          expect(extraction).to be_valid
        end
      end

      it "rejects an unknown status value" do
        rejected =
          begin
            extraction.status = "weird-state"
            !extraction.valid?
          rescue ArgumentError
            true
          end
        expect(rejected).to be(true)
      end

      it "does NOT accept the SourceDocument-only 'extracting' status" do
        rejected =
          begin
            extraction.status = "extracting"
            !extraction.valid?
          rescue ArgumentError
            true
          end
        expect(rejected).to be(true)
      end

      # SourceExtraction permits "skipped" so the job can
      # record a row when it bails pre-Claude on size/MIME guards. This tracks
      # the extractor's "we tried and bailed" outcome distinctly from the
      # SourceDocument's "we never extracted" status.
      it "accepts the 'skipped' status (set when job bails pre-Claude)" do
        extraction.status = "skipped"
        expect(extraction).to be_valid
      end
    end
  end

  describe "defaults" do
    it "defaults note_count to 0 on a freshly-built record" do
      record = described_class.new(valid_attrs)
      expect(record.note_count).to eq(0)
    end

    it "persists note_count: 0 by default" do
      record = described_class.create!(valid_attrs)
      expect(record.reload.note_count).to eq(0)
    end
  end

  # rubocop:disable RSpec/MultipleMemoizedHelpers -- inherits valid_attrs scaffold from outer file scope
  describe "#start!" do
    let(:extraction) { described_class.create!(valid_attrs) }

    it "sets status to 'running'" do
      expect { extraction.start! }
        .to change { extraction.reload.status }.from("pending").to("running")
    end

    it "sets started_at to a non-nil time" do
      expect { extraction.start! }
        .to change { extraction.reload.started_at }.from(nil)
    end

    it "runs validations on transition (raises RecordInvalid when extractor_version is blank)" do
      # If start! used update_columns it would skip validations and silently
      # persist an invalid record. Forcing a violation in-memory and calling
      # start! must surface ActiveRecord::RecordInvalid.
      extraction.extractor_version = nil
      expect { extraction.start! }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end

  describe "#finish!" do
    let(:extraction) { described_class.create!(valid_attrs.merge(status: "running", started_at: 1.minute.ago)) }

    it "sets status to 'completed'" do
      expect { extraction.finish!(note_count: 3) }
        .to change { extraction.reload.status }.from("running").to("completed")
    end

    it "sets finished_at to a non-nil time" do
      expect { extraction.finish!(note_count: 3) }
        .to change { extraction.reload.finished_at }.from(nil)
    end

    it "writes note_count from the kwarg" do
      extraction.finish!(note_count: 7)
      expect(extraction.reload.note_count).to eq(7)
    end

    it "accepts note_count: 0 (no notes extracted)" do
      extraction.finish!(note_count: 0)
      expect(extraction.reload.note_count).to eq(0)
      expect(extraction.status).to eq("completed")
    end
  end

  describe "#fail!" do
    let(:extraction)    { described_class.create!(valid_attrs.merge(status: "running", started_at: 1.minute.ago)) }
    let(:error_payload) { { "class" => "Anthropic::APIError", "message" => "rate limited", "retryable" => true } }

    it "sets status to 'failed'" do
      expect { extraction.fail!(error: error_payload) }
        .to change { extraction.reload.status }.from("running").to("failed")
    end

    it "sets finished_at to a non-nil time" do
      expect { extraction.fail!(error: error_payload) }
        .to change { extraction.reload.finished_at }.from(nil)
    end

    it "writes error_payload as a JSON-compatible hash" do
      extraction.fail!(error: error_payload)
      expect(extraction.reload.error_payload).to eq(error_payload)
    end
  end

  # ---------------------------------------------------------------------------
  # Day-2 contract hardening (Solid Queue worker callers).
  #
  # Workers will pass idiomatic Ruby symbol-key hashes to `fail!` and may be
  # retried. The model must (a) round-trip symbol keys into stable string-key
  # JSONB, (b) refuse any-to-any state transitions that hide retry/double-call
  # bugs, and (c) reject non-Hash error payloads at the boundary.
  # ---------------------------------------------------------------------------

  describe "error_payload symbol-key normalization" do
    let(:extraction) { described_class.create!(valid_attrs.merge(status: "running", started_at: 1.minute.ago)) }

    it "stringifies top-level symbol keys on persist" do
      extraction.error_payload = { class: "Anthropic::APIError", message: "rate limited" }
      extraction.save!
      reloaded = described_class.find(extraction.id)
      expect(reloaded.error_payload).to eq(
        "class" => "Anthropic::APIError",
        "message" => "rate limited"
      )
    end

    it "deep-stringifies nested symbol keys on persist" do
      extraction.error_payload = { retry: { count: 3, max: 5 } }
      extraction.save!
      reloaded = described_class.find(extraction.id)
      expect(reloaded.error_payload).to eq("retry" => { "count" => 3, "max" => 5 })
    end

    it "allows nil error_payload (jsonb is nullable)" do
      extraction.error_payload = nil
      expect { extraction.save! }.not_to raise_error
      expect(extraction.reload.error_payload).to be_nil
    end

    it "preserves the existing string-key :failed factory trait shape (regression)" do
      failed_extraction = FactoryBot.create(:source_extraction, :failed, source_document: source_document)
      expect(failed_extraction.reload.error_payload).to eq(
        "class" => "Anthropic::APIError",
        "message" => "boom",
        "retryable" => false
      )
    end
  end

  describe "#start! state-transition guards" do
    it "raises when called on status 'running' (worker double-start)" do
      extraction = described_class.create!(valid_attrs.merge(status: "running", started_at: 1.minute.ago))
      expect { extraction.start! }.to raise_error(ActiveRecord::RecordInvalid, /running/)
    end

    it "raises when called on status 'completed'" do
      extraction = described_class.create!(
        valid_attrs.merge(status: "completed", started_at: 2.minutes.ago, finished_at: 1.minute.ago, note_count: 3)
      )
      expect { extraction.start! }.to raise_error(ActiveRecord::RecordInvalid, /completed/)
    end

    it "raises when called on status 'failed'" do
      extraction = described_class.create!(
        valid_attrs.merge(
          status:        "failed",
          started_at:    2.minutes.ago,
          finished_at:   1.minute.ago,
          error_payload: { "class" => "X", "message" => "y" }
        )
      )
      expect { extraction.start! }.to raise_error(ActiveRecord::RecordInvalid, /failed/)
    end

    it "succeeds and transitions pending -> running (existing happy path, regression)" do
      extraction = described_class.create!(valid_attrs)
      expect { extraction.start! }
        .to change { extraction.reload.status }.from("pending").to("running")
    end
  end

  describe "#finish! state-transition guards" do
    it "raises when called on status 'pending' (would skip 'running')" do
      extraction = described_class.create!(valid_attrs)
      expect { extraction.finish!(note_count: 3) }.to raise_error(ActiveRecord::RecordInvalid, /pending/)
    end

    it "raises when called on status 'completed' (already finished)" do
      extraction = described_class.create!(
        valid_attrs.merge(status: "completed", started_at: 2.minutes.ago, finished_at: 1.minute.ago, note_count: 3)
      )
      expect { extraction.finish!(note_count: 3) }.to raise_error(ActiveRecord::RecordInvalid, /completed/)
    end

    it "raises when called on status 'failed'" do
      extraction = described_class.create!(
        valid_attrs.merge(
          status:        "failed",
          started_at:    2.minutes.ago,
          finished_at:   1.minute.ago,
          error_payload: { "class" => "X", "message" => "y" }
        )
      )
      expect { extraction.finish!(note_count: 3) }.to raise_error(ActiveRecord::RecordInvalid, /failed/)
    end

    it "succeeds and transitions running -> completed (existing happy path, regression)" do
      extraction = described_class.create!(valid_attrs.merge(status: "running", started_at: 1.minute.ago))
      expect { extraction.finish!(note_count: 3) }
        .to change { extraction.reload.status }.from("running").to("completed")
    end
  end

  describe "#fail! state-transition guards" do
    let(:err) { { "class" => "Anthropic::APIError", "message" => "boom", "retryable" => false } }

    it "raises when called on status 'completed' (already finished cleanly)" do
      extraction = described_class.create!(
        valid_attrs.merge(status: "completed", started_at: 2.minutes.ago, finished_at: 1.minute.ago, note_count: 3)
      )
      expect { extraction.fail!(error: err) }.to raise_error(ActiveRecord::RecordInvalid, /completed/)
    end

    it "raises when called on status 'failed' (double-fail)" do
      extraction = described_class.create!(
        valid_attrs.merge(
          status:        "failed",
          started_at:    2.minutes.ago,
          finished_at:   1.minute.ago,
          error_payload: err
        )
      )
      expect { extraction.fail!(error: err) }.to raise_error(ActiveRecord::RecordInvalid, /failed/)
    end

    it "succeeds when called on status 'pending' (worker killed before start!)" do
      extraction = described_class.create!(valid_attrs)
      expect { extraction.fail!(error: err) }
        .to change { extraction.reload.status }.from("pending").to("failed")
    end

    it "succeeds when called on status 'running' (existing happy path, regression)" do
      extraction = described_class.create!(valid_attrs.merge(status: "running", started_at: 1.minute.ago))
      expect { extraction.fail!(error: err) }
        .to change { extraction.reload.status }.from("running").to("failed")
    end
  end

  describe "#fail! argument validation" do
    let(:extraction) { described_class.create!(valid_attrs.merge(status: "running", started_at: 1.minute.ago)) }

    it "raises ArgumentError when error: nil" do
      expect { extraction.fail!(error: nil) }.to raise_error(ArgumentError, /Hash/)
    end

    it "raises ArgumentError when error: is a String" do
      expect { extraction.fail!(error: "rate limit") }.to raise_error(ArgumentError, /Hash/)
    end

    it "raises ArgumentError when error: is an Integer" do
      expect { extraction.fail!(error: 42) }.to raise_error(ArgumentError, /Hash/)
    end

    it "raises ArgumentError when error: is an Array" do
      expect { extraction.fail!(error: []) }.to raise_error(ArgumentError, /Hash/)
    end

    it "succeeds when error: is a Hash (regression for the happy path)" do
      expect { extraction.fail!(error: { "class" => "X", "message" => "y" }) }
        .to change { extraction.reload.status }.from("running").to("failed")
    end

    # Mutation guard: pin the Hash-check-before-state-guard ordering. If the
    # guards were reversed, calling fail!(error: <non-Hash>) on a non-allowed
    # state ('completed') would raise RecordInvalid (state guard fires first)
    # rather than ArgumentError. The contract is "validate input shape FIRST,
    # then validate state" so callers see argument bugs distinctly from
    # state-machine bugs regardless of current status.
    it "raises ArgumentError (not RecordInvalid) when error is non-Hash AND status is non-allowed" do
      completed = described_class.create!(
        valid_attrs.merge(status: "completed", started_at: 2.minutes.ago, finished_at: 1.minute.ago, note_count: 3)
      )
      expect { completed.fail!(error: "rate limit") }.to raise_error(ArgumentError, /Hash/)
    end
  end

  describe "#start! atomicity (does not overwrite existing started_at)" do
    it "leaves started_at unchanged after a guarded raise from running" do
      extraction = described_class.create!(valid_attrs)
      extraction.start!                                # pending -> running, sets started_at
      original_started_at = extraction.reload.started_at
      expect(original_started_at).not_to be_nil

      expect { extraction.start! }.to raise_error(ActiveRecord::RecordInvalid)

      expect(extraction.reload.started_at).to be_within(1.second).of(original_started_at)
    end
  end

  describe "belongs_to :source_document presence" do
    it "is invalid without a source_document (Rails 5+ default-required)" do
      record = described_class.new(extractor_version: "x", source_document: nil)
      expect(record).not_to be_valid
      expect(record.errors[:source_document]).to include("must exist")
    end
  end

  describe "#start! exception message includes the current status word (worker debugging)" do
    # Pin: the assert_status_in! message format embeds the current status
    # verbatim ("current: \"running\"") so worker stack traces in Solid Queue
    # logs name the offending state without log-grepping. Asserts on the raw
    # exception message rather than a generic regex match, so a future GREEN
    # that drops `current: ...` from the message format flips this red.
    it "names the current status 'running' in the exception message" do
      extraction = described_class.create!(valid_attrs.merge(status: "running", started_at: 1.minute.ago))
      err = nil
      begin
        extraction.start!
      rescue ActiveRecord::RecordInvalid => e
        err = e
      end
      expect(err).not_to be_nil
      expect(err.message).to include("running")
    end
  end

  describe "#error_payload= return value" do
    # Pin the writer's return shape so callers using Ruby's normal assignment
    # semantics (`extraction.error_payload = h`) get the standard contract:
    # the literal expression evaluates to the right-hand side regardless of
    # what super returns. The override path goes through deep_stringify_keys
    # before super, so the persisted form is string-keyed; the *return value*
    # of the assignment expression remains the original argument by Ruby
    # language rules. This test pins the language-level guarantee.
    it "evaluates to the assigned value (Ruby setter assignment-expression rule)" do
      extraction = described_class.create!(valid_attrs.merge(status: "running", started_at: 1.minute.ago))
      original = { foo: 1 }
      result = (extraction.error_payload = original)
      expect(result).to equal(original)
    end
  end
  # rubocop:enable RSpec/MultipleMemoizedHelpers

  describe ":completed factory trait timing" do
    # Pin: the :completed trait sets started_at via `1.minute.ago` (lazy
    # block) and finished_at via `Time.current` (lazy block). FactoryBot
    # evaluates the blocks left-to-right at build time, so started_at is
    # always evaluated first and is always strictly less than finished_at —
    # no clock skew, no equal-timestamp edge case.
    it "yields started_at strictly before finished_at on a freshly built record" do
      extraction = FactoryBot.build(:source_extraction, :completed)
      expect(extraction.started_at).to be < extraction.finished_at
    end
  end

  # ---------------------------------------------------------------------------
  # T1 (papercuts group H, Finding 4) — SourceExtraction soft-delete contract.
  #
  # Cascading soft-delete from SourceDocument requires:
  #   - source_extractions.deleted_at column (timestamptz, nullable)
  #   - SourceExtraction.live scope returning non-tombstoned rows
  #   - association from SourceDocument#source_extractions (bare) surfacing all
  # ---------------------------------------------------------------------------

  describe "deleted_at column (Finding 4 schema)" do
    it "has a timestamptz deleted_at column" do
      expect(described_class.column_for_attribute(:deleted_at).sql_type_metadata.sql_type)
        .to match(/timestamp/i)
    end

    it "deleted_at is nullable at the DB level" do
      expect(described_class.column_for_attribute(:deleted_at).null).to be(true)
    end

    it "has a partial index on source_document_id WHERE deleted_at IS NULL (efficient .live filter)" do
      indexes = ActiveRecord::Base.connection.indexes(described_class.table_name)
      partial = indexes.find { |i| i.name == "idx_source_extractions_live_by_document" }
      expect(partial).not_to be_nil, "expected index idx_source_extractions_live_by_document to exist"
      expect(partial.columns).to eq([ "source_document_id" ])
      expect(partial.where).to match(/deleted_at IS NULL/i)
    end
  end

  describe "scope :live (Finding 4)" do
    let(:doc_a) do
      SourceDocument.create!(
        id:             SecureRandom.uuid,
        tenant_id:      tenant.id,
        project_id:     project_id,
        filename:       "a.md",
        relative_path:  "a.md",
        mime_type:      "text/markdown",
        byte_size:      10,
        status:         "pending"
      )
    end

    it "responds to .live as a public class scope" do
      expect(described_class).to respond_to(:live)
    end

    it "returns only records where deleted_at IS NULL" do
      live = described_class.create!(
        source_document:   doc_a,
        extractor_version: "x:1.0",
        status:            "pending"
      )
      tombstoned = described_class.create!(
        source_document:   doc_a,
        extractor_version: "x:1.0",
        status:            "pending",
        deleted_at:        Time.current
      )

      ids = described_class.live.pluck(:id)
      expect(ids).to include(live.id)
      expect(ids).not_to include(tombstoned.id)
    end

    it ".all (bare relation) returns all records including tombstoned ones" do
      # Pin: SourceExtraction does NOT use default_scope — same posture as
      # the new SourceDocument contract. Bare .all surfaces tombstones.
      live = described_class.create!(
        source_document:   doc_a,
        extractor_version: "x:1.0",
        status:            "pending"
      )
      tombstoned = described_class.create!(
        source_document:   doc_a,
        extractor_version: "x:1.0",
        status:            "pending",
        deleted_at:        Time.current
      )

      ids = described_class.all.pluck(:id)
      expect(ids).to include(live.id, tombstoned.id)
    end
  end
end
