# frozen_string_literal: true

# SourceDocumentExtractionJob — specs.
#
# Pins the orchestrator's contract: Action Cable broadcast events, author
# identity, Bird-set frontmatter keys, single-note pass-through extraction,
# partial vs total per-note failure handling, the in-job retry-once on 5xx,
# discard_on RecordNotFound, idempotency (explicitly NON-idempotent), and
# status transitions on both source_document and source_extraction.
#
# All BrainClient calls are stubbed; ActionCable broadcasts are intercepted
# via `allow(ActionCable.server).to receive(:broadcast)`.
require "rails_helper"

# rubocop:disable RSpec/MultipleMemoizedHelpers, RSpec/AnyInstance, RSpec/MessageChain
# Many `let` scaffolds mirror the orchestrator's surface area (project_id,
# upload_batch_id, source_document, brain_client, channel_name, etc.) —
# restructuring would not improve readability. AnyInstance + MessageChain
# are required to stub `SourceDocument#file.download` (ActiveStorage) without
# tying every example to a fixture-file upload through Postgres-backed AS.
RSpec.describe SourceDocumentExtractionJob, type: :job do
  include ActiveJob::TestHelper

  # ---------------------------------------------------------------------------
  # Shared setup
  # ---------------------------------------------------------------------------

  let(:project_id)      { SecureRandom.uuid }
  let(:upload_batch_id) { SecureRandom.uuid }
  let(:channel_name)    { "project_upload_progress:#{project_id}:#{upload_batch_id}" }

  let(:doc_body) { "# Big Doc\n\n" + ("paragraph " * 500) }

  let(:source_document) do
    create(
      :source_document,

      project_id:      project_id,
      upload_batch_id: upload_batch_id,
      filename:        "ideas/big.md",
      relative_path:   "ideas/big.md",
      byte_size:       doc_body.bytesize,
      status:          "pending"
    )
  end

  let(:brain_client) { instance_double(BrainClient) }

  before do
    # Default: stub the file body read so we don't depend on AS download.
    allow_any_instance_of(SourceDocument).to receive_message_chain(:file, :download).and_return(doc_body)
    # Some specs check attached?; default true
    allow_any_instance_of(SourceDocument).to receive_message_chain(:file, :attached?).and_return(true)

    allow(BrainClient).to receive(:new).and_return(brain_client)
    allow(brain_client).to receive(:create_note).and_return("id" => SecureRandom.uuid)
    allow(brain_client).to receive(:distill_batch)

    allow(ActionCable.server).to receive(:broadcast)
  end

  # ---------------------------------------------------------------------------
  # Constants
  # ---------------------------------------------------------------------------

  describe "constants" do
    it "exposes AUTHOR_TYPE = 'ce:AgentAuthor'" do
      expect(described_class::AUTHOR_TYPE).to eq("ce:AgentAuthor")
    end

    it "exposes AUTHOR_ID pinned to 'finch-extractor:pass-through:1.0.0'" do
      expect(described_class::AUTHOR_ID).to eq("finch-extractor:pass-through:1.0.0")
    end

    it "exposes MAX_CONCURRENCY = 5 for T3 wiring" do
      expect(described_class::MAX_CONCURRENCY).to eq(5)
    end

    it "uses the :extraction named queue" do
      expect(described_class.new.queue_name).to eq("extraction")
    end
  end

  # ---------------------------------------------------------------------------
  # Tenant resolution from the row
  # ---------------------------------------------------------------------------

  describe "tenant resolution" do
    it "passes source_document.tenant_id to BrainClient.new" do
      # The expected tenant_id must come from the row, not from ENV.
      expected_tenant_id = source_document.tenant_id
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(BrainClient).to have_received(:new).with(hash_including(tenant_id: expected_tenant_id))
    end

    it "discards via parent discard_on MissingTenantError when no tenant_id kwarg and no current_tenant" do
      # Under the ApplicationJob around_perform contract, a job enqueued
      # without a `tenant_id:` kwarg AND no ambient `current_tenant` raises
      # MissingTenantError from the callback — RLS depends on this.
      # The parent's `discard_on MissingTenantError` swallows the raise at
      # perform_now (programmer-error jobs must not retry in Solid Queue).
      # Cluster C1 re-registers discard_on at the SDE level so it's found
      # before the noisy `rescue_from StandardError`. The contract pinned
      # here is: perform_now must NOT raise, and perform must NOT execute.
      sd = source_document
      ActsAsTenant.without_tenant do
        expect {
          described_class.perform_now(sd.id)
        }.not_to raise_error
      end
      expect(BrainClient).not_to have_received(:new)
    end

    it "does not consult ENV['FINCH_TENANT_SLUG'] for tenant resolution" do
      # Remove the env var entirely so any ENV-driven fallback path would
      # produce a nil/missing tenant rather than the row's tenant_id.
      # If the impl reads ENV, it will either raise (no fallback) or produce a
      # different tenant than what's on the record — either way the
      # BrainClient.new assertion above would fail. This spec asserts the
      # happy path still succeeds without the env var present.
      ENV.delete("FINCH_TENANT_SLUG")
      expect { described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id) }.not_to raise_error
    end
  end

  # ---------------------------------------------------------------------------
  # Happy path — single pass-through note
  # ---------------------------------------------------------------------------

  describe "happy path with single pass-through note" do
    it "marks source_extraction completed with note_count=1" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      expect(extraction.status).to eq("completed")
      expect(extraction.note_count).to eq(1)
    end

    it "marks source_document completed" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(source_document.reload.status).to eq("completed")
    end

    it "creates exactly one Brain note" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client).to have_received(:create_note).once
    end

    it "broadcasts doc_extracting at start with filename payload" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(ActionCable.server).to have_received(:broadcast).with(
        channel_name,
        hash_including(event: "doc_extracting",
                       source_document_id: source_document.id,
                       filename: "ideas/big.md")
      )
    end

    it "broadcasts doc_completed at end with notes_created=1" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(ActionCable.server).to have_received(:broadcast).with(
        channel_name,
        hash_including(event: "doc_completed",
                       source_document_id: source_document.id,
                       notes_created: 1)
      )
    end
  end

  # ---------------------------------------------------------------------------
  # Author identity + Bird-set frontmatter on every create_note call
  # ---------------------------------------------------------------------------

  describe "create_note payload" do
    it "passes AUTHOR_TYPE on every call" do
      # Accumulator pattern: captures every invocation and asserts universally
      # rather than using a block-as-filter (which only checks one call).
      brain_client_calls = []
      allow(brain_client).to receive(:create_note) do |_pid, **kw|
        brain_client_calls << kw
        { "id" => SecureRandom.uuid }
      end
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client_calls).not_to be_empty
      brain_client_calls.each do |kw|
        expect(kw[:author_type]).to eq("ce:AgentAuthor")
      end
    end

    it "passes AUTHOR_ID on every call" do
      # Accumulator pattern: captures every invocation and asserts universally
      # rather than using a block-as-filter (which only checks one call).
      brain_client_calls = []
      allow(brain_client).to receive(:create_note) do |_pid, **kw|
        brain_client_calls << kw
        { "id" => SecureRandom.uuid }
      end
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client_calls).not_to be_empty
      brain_client_calls.each do |kw|
        expect(kw[:author_id]).to eq("finch-extractor:pass-through:1.0.0")
      end
    end

    it "passes the source_document.project_id as the first positional arg" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client).to have_received(:create_note)
        .with(project_id, anything).at_least(:once)
    end

    it "sets frontmatter[:path] to the directory of relative_path" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client).to have_received(:create_note).at_least(:once) do |_pid, **kwargs|
        expect(kwargs[:frontmatter]["path"] || kwargs[:frontmatter][:path]).to eq("ideas")
      end
    end

    it "sets frontmatter[:sourcedFrom] to the source_document.id" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client).to have_received(:create_note).at_least(:once) do |_pid, **kwargs|
        expect(kwargs[:frontmatter]["sourcedFrom"] || kwargs[:frontmatter][:sourcedFrom])
          .to eq(source_document.id)
      end
    end

    it "sets frontmatter[:extractorRun] to the source_extraction.id" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      expect(brain_client).to have_received(:create_note).at_least(:once) do |_pid, **kwargs|
        expect(kwargs[:frontmatter]["extractorRun"] || kwargs[:frontmatter][:extractorRun])
          .to eq(extraction.id)
      end
    end

    it "sets frontmatter[:extractorVersion] to AUTHOR_ID" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client).to have_received(:create_note).at_least(:once) do |_pid, **kwargs|
        expect(kwargs[:frontmatter]["extractorVersion"] || kwargs[:frontmatter][:extractorVersion])
          .to eq("finch-extractor:pass-through:1.0.0")
      end
    end

    it "passes title derived from filename, body from file content, type ce:Page" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client).to have_received(:create_note).with(
        anything,
        hash_including(title: "big", body: a_kind_of(String), type: "ce:Page", aliases: [])
      )
    end
  end

  # ---------------------------------------------------------------------------
  # Single-note pass-through (with frontmatter title)
  # ---------------------------------------------------------------------------

  describe "single-note pass-through" do
    let(:tiny_body) { "short body content under 2KB\n" }

    let(:source_document) do
      create(
        :source_document,
        project_id: project_id, upload_batch_id: upload_batch_id,
        filename: "tiny.md", relative_path: "notes/tiny.md",
        byte_size: tiny_body.bytesize,
        yaml_frontmatter: { "title" => "Pre-Formatted Title", "aliases" => [ "Tiny", "Wee" ] }
      )
    end

    before do
      allow_any_instance_of(SourceDocument).to receive_message_chain(:file, :download).and_return(tiny_body)
    end

    it "creates exactly one Brain note" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client).to have_received(:create_note).once
    end

    it "uses the frontmatter title verbatim" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client).to have_received(:create_note)
        .with(anything, hash_including(title: "Pre-Formatted Title"))
    end

    it "uses the full file body verbatim" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client).to have_received(:create_note)
        .with(anything, hash_including(body: tiny_body))
    end

    it "uses type ce:Page" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client).to have_received(:create_note)
        .with(anything, hash_including(type: "ce:Page"))
    end

    it "propagates aliases from yaml_frontmatter" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client).to have_received(:create_note)
        .with(anything, hash_including(aliases: [ "Tiny", "Wee" ]))
    end

    it "passes the source_document's yaml_frontmatter through into the merged frontmatter" do
      # Mutation guard: protects build_pass_through_note's `frontmatter: fm`
      # against a swap to `{}` — without this, a regression that stripped
      # pass-through frontmatter would silently pass.
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(brain_client).to have_received(:create_note) do |_pid, **kwargs|
        fm = kwargs[:frontmatter]
        expect(fm["title"] || fm[:title]).to eq("Pre-Formatted Title")
      end
    end

    it "marks source_extraction completed with note_count=1" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      expect(extraction.status).to eq("completed")
      expect(extraction.note_count).to eq(1)
    end

    it "still broadcasts doc_extracting and doc_completed" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(ActionCable.server).to have_received(:broadcast)
        .with(channel_name, hash_including(event: "doc_extracting"))
      expect(ActionCable.server).to have_received(:broadcast)
        .with(channel_name, hash_including(event: "doc_completed", notes_created: 1))
    end

    context "when aliases missing in yaml_frontmatter" do
      let(:source_document) do
        create(
          :source_document,
          project_id: project_id, upload_batch_id: upload_batch_id,
          filename: "tiny.md", relative_path: "tiny.md",
          byte_size: tiny_body.bytesize,
          yaml_frontmatter: { "title" => "Has Title" }
        )
      end

      it "passes aliases: []" do
        described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
        expect(brain_client).to have_received(:create_note)
          .with(anything, hash_including(aliases: []))
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Single-note failure handling
  # ---------------------------------------------------------------------------

  describe "single-note failure (4xx)" do
    before do
      allow(brain_client).to receive(:create_note)
        .and_raise(BrainClient::ValidationError.new("invalid", upstream_status: 400))
    end

    it "marks source_extraction failed" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      expect(extraction.status).to eq("failed")
    end

    it "marks source_document failed" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(source_document.reload.status).to eq("failed")
    end

    it "records note_count=0" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      expect(extraction.note_count).to eq(0)
    end

    it "broadcasts doc_failed with an error_summary mentioning total + the word 'failed'" do
      # Mutation guard: pin substring content so a literal swap to "x" or
      # any string that loses meaning fails the spec.
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(ActionCable.server).to have_received(:broadcast).with(
        channel_name,
        hash_including(event: "doc_failed", source_document_id: source_document.id)
      ) do |_ch, payload|
        summary = payload[:error_summary] || payload["error_summary"]
        expect(summary).to match(/all 1 notes failed/)
      end
    end

    it "records the per-note failure list in error_payload (mutation guard for nil error_payload)" do
      # Mutation guard: a swap of `error_payload: error_payload` to `nil`
      # in finalize would otherwise pass — assert the structured payload
      # is present in the all-failed path.
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      notes_errors = extraction.error_payload && (extraction.error_payload["notes"] || extraction.error_payload[:notes])
      expect(notes_errors).to be_an(Array)
      expect(notes_errors.length).to eq(1)
    end
  end

  # ---------------------------------------------------------------------------
  # Per-note rescue covers all BrainClient::UpstreamError subclasses
  #
  # The existing impl rescues only ValidationError and NotFound. Any other
  # UpstreamError subclass (Unauthorized, Conflict, PayloadTooLarge) or the
  # parent UpstreamError (network/transport failure) escapes the per-note
  # rescue, hits rescue_from StandardError, and discards all already-succeeded
  # note progress by marking the WHOLE extraction failed.
  # ---------------------------------------------------------------------------

  describe "per-note rescue covers all BrainClient::UpstreamError subclasses" do
    [
      [ BrainClient::Unauthorized,    "unauthorized",    401 ],
      [ BrainClient::Conflict,        "conflict",        409 ],
      [ BrainClient::PayloadTooLarge, "payload_too_large", 413 ],
      [ BrainClient::NotFound,        "not_found",       404 ]
    ].each do |error_class, _code, status|
      context "when the single note raises #{error_class}" do
        before do
          allow(brain_client).to receive(:create_note)
            .and_raise(error_class.new("brain refused", upstream_status: status))
        end

        it "captures #{error_class} in error_payload[:notes]" do
          described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
          extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
          notes_errors = extraction.error_payload && (extraction.error_payload["notes"] || extraction.error_payload[:notes])
          expect(notes_errors).to be_an(Array)
          expect(notes_errors.length).to eq(1)
        end

        it "marks the extraction failed with note_count=0 (single note failed)" do
          described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
          extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
          expect(extraction.status).to eq("failed")
          expect(extraction.note_count).to eq(0)
        end

        it "does not propagate #{error_class} to rescue_from (no fatal marker)" do
          described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
          extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
          fatal = extraction.error_payload && (extraction.error_payload["fatal"] || extraction.error_payload[:fatal])
          expect(fatal).to be_nil
        end
      end
    end

    context "when the single note raises the parent BrainClient::UpstreamError (network/transport failure)" do
      before do
        allow(brain_client).to receive(:create_note)
          .and_raise(BrainClient::UpstreamError.new("connection refused", upstream_status: nil))
      end

      it "captures the parent UpstreamError in error_payload[:notes]" do
        described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
        extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
        notes_errors = extraction.error_payload && (extraction.error_payload["notes"] || extraction.error_payload[:notes])
        expect(notes_errors).to be_an(Array)
        expect(notes_errors.length).to eq(1)
      end

      it "marks the extraction failed with note_count=0 for a transport failure" do
        described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
        extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
        expect(extraction.status).to eq("failed")
        expect(extraction.note_count).to eq(0)
      end
    end
  end

  describe "single-note failure — NotFound variant" do
    # BrainClient::NotFound (404) is separately listed in create_note_with_retry's
    # rescue clause — pin it independently so a removal of the NotFound clause is caught.
    before do
      allow(brain_client).to receive(:create_note)
        .and_raise(BrainClient::NotFound.new("project not found on Brain", upstream_status: 404))
    end

    it "marks source_extraction failed when the note raises NotFound" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      expect(extraction.status).to eq("failed")
    end

    it "records note_count=0 when the note raises NotFound" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      expect(extraction.note_count).to eq(0)
    end

    it "records the note in error_payload[:notes]" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      notes_errors = extraction.error_payload && (extraction.error_payload["notes"] || extraction.error_payload[:notes])
      expect(notes_errors).to be_an(Array)
      expect(notes_errors.length).to eq(1)
    end

    it "does not propagate NotFound to rescue_from (no fatal marker)" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      fatal = extraction.error_payload && (extraction.error_payload["fatal"] || extraction.error_payload[:fatal])
      expect(fatal).to be_nil
    end
  end

  # ---------------------------------------------------------------------------
  # 5xx retry-once-in-job
  # ---------------------------------------------------------------------------

  describe "BrainClient::ServerError retry-once" do
    context "when first call 5xx, second succeeds" do
      before do
        attempt_count = 0
        allow(brain_client).to receive(:create_note) do |_pid, **_kwargs|
          attempt_count += 1
          if attempt_count == 1
            raise BrainClient::ServerError.new("upstream 500", upstream_status: 500)
          end
          { "id" => SecureRandom.uuid }
        end
      end

      it "retries the failing note exactly once and counts it as success" do
        described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
        extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
        expect(extraction.note_count).to eq(1)
      end

      it "calls create_note 2 times total (1 note + 1 retry)" do
        described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
        expect(brain_client).to have_received(:create_note).exactly(2).times
      end
    end

    context "when 5xx on both attempts" do
      before do
        allow(brain_client).to receive(:create_note)
          .and_raise(BrainClient::ServerError.new("upstream 500", upstream_status: 500))
      end

      it "captures it as a failure after the second attempt" do
        described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
        extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
        expect(extraction.note_count).to eq(0)
        notes_errors = extraction.error_payload["notes"] || extraction.error_payload[:notes]
        expect(notes_errors.length).to eq(1)
      end

      it "tries exactly twice (initial + 1 retry, then gives up)" do
        described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
        expect(brain_client).to have_received(:create_note).exactly(2).times
      end
    end
  end

  # ---------------------------------------------------------------------------
  # StandardError rescue_from — failure path
  # ---------------------------------------------------------------------------

  describe "rescue_from StandardError marks extraction failed" do
    before do
      # Simulate a fatal error during file download
      allow_any_instance_of(SourceDocument).to receive_message_chain(:file, :download)
        .and_raise(RuntimeError, "download failed")
      begin
        described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      rescue StandardError
        # rescue_from re-raises after marking failed; swallow for assertions
      end
    end

    let(:extraction) do
      SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
    end

    it "marks source_extraction failed" do
      expect(extraction.status).to eq("failed")
    end

    it "lands the fatal exception message in error_payload['fatal']" do
      fatal = extraction.error_payload && (extraction.error_payload["fatal"] || extraction.error_payload[:fatal])
      expect(fatal).to be_a(String).and(include("download failed"))
    end

    it "marks source_document failed" do
      expect(source_document.reload.status).to eq("failed")
    end

    it "broadcasts doc_failed with the exception message as error_summary" do
      expect(ActionCable.server).to have_received(:broadcast).with(
        channel_name,
        hash_including(event: "doc_failed", source_document_id: source_document.id)
      ) do |_ch, payload|
        summary = payload[:error_summary] || payload["error_summary"]
        expect(summary).to include("download failed")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # F17 / F18 / F19 — mid-flight tombstone (race between SourceDocument.live.find_by
  # returning a live record and the job's first DB write).
  #
  # Today the job loads the record via `SourceDocument.live.find_by`, then proceeds
  # unconditionally to `update_column(:status, "extracting")`, `SourceExtraction.create!`,
  # and broadcasts. If a concurrent `soft_delete!` tombstones the row in between, the
  # job:
  #   - writes status="extracting"/"completed" via update_column (which bypasses
  #     the .live scope) onto a tombstoned row,
  #   - creates a SourceExtraction whose parent is tombstoned,
  #   - broadcasts doc_extracting / doc_completed for a deleted document.
  #
  # The contract: detect a mid-flight tombstone and abort silently — no extraction
  # row, no status write, no broadcast, no exception.
  # ---------------------------------------------------------------------------

  describe "when source_document is tombstoned between find_by and first write (F17/F18/F19)" do
    before do
      # T3-AtomicClaim: simulate a concurrent soft_delete! that commits BEFORE
      # the job's atomic UPDATE. Tombstone the row so the WHERE deleted_at IS
      # NULL predicate filters it out (rows_claimed == 0) and the job aborts
      # with no broadcast, no extraction row, no status flip.
      SourceDocument.where(id: source_document.id).update_all(deleted_at: Time.current)
    end

    it "does not create a SourceExtraction row" do
      expect {
        described_class.perform_now(source_document.id)
      }.not_to(change { SourceExtraction.where(source_document_id: source_document.id).count })
    end

    it "does not flip the source_document status away from 'pending' on the tombstoned row" do
      described_class.perform_now(source_document.id)
      # Read the actual DB row — the .live scope filters tombstones, so use a
      # bare lookup. status must NOT have been advanced to extracting/completed
      # on a tombstoned row.
      reloaded_status = SourceDocument.where(id: source_document.id).pick(:status)
      expect(reloaded_status).to eq("pending")
    end

    it "does not call BrainClient#create_note for a tombstoned doc" do
      # No-side-effects-on-tombstone: the job must abort BEFORE any external
      # work. Today's code reaches finalize() and calls create_note 3 times.
      described_class.perform_now(source_document.id)
      expect(brain_client).not_to have_received(:create_note)
    end

    it "does not broadcast any ActionCable event" do
      described_class.perform_now(source_document.id)
      expect(ActionCable.server).not_to have_received(:broadcast)
    end

    # F35 (C10): the mid-flight tombstone abort path emits a structured info log
    # so operators can correlate "no extraction row appeared" with "the doc was
    # deleted before the atomic claim landed." Pin the substring
    # "not live at job entry, skipping" so a regression that drops the log line
    # (or that changes the log level to debug) is caught.
    it "logs an info-level message naming the abort condition" do
      allow(Rails.logger).to receive(:info).and_call_original
      described_class.perform_now(source_document.id)
      expect(Rails.logger).to have_received(:info)
        .with(a_string_including("not live at job entry, skipping"))
        .at_least(:once)
    end

    it "log message includes the source_document_id for operator correlation" do
      allow(Rails.logger).to receive(:info).and_call_original
      described_class.perform_now(source_document.id)
      expect(Rails.logger).to have_received(:info)
        .with(a_string_including(source_document.id.to_s))
        .at_least(:once)
    end
  end

  # ---------------------------------------------------------------------------
  # T3-AtomicClaim (sauce-tcen) — atomic UPDATE status claim contract
  #
  # The T2 fix used a two-step probe: SELECT FOR UPDATE SKIP LOCKED, then a
  # separate update_column. The row lock is released after the SELECT commits,
  # so a soft_delete! that commits BETWEEN the recheck and the first write
  # still flips status='extracting' on a tombstoned row, creates a
  # SourceExtraction against a dead parent, and broadcasts on a deleted doc.
  #
  # The fix: replace fetch+recheck+update with a single atomic statement —
  #
  #   rows_claimed = SourceDocument.where(id: id, deleted_at: nil)
  #                                .update_all(status: "extracting")
  #   return if rows_claimed == 0
  #
  # PostgreSQL evaluates the WHERE predicate and the SET in a single statement
  # under a row-level lock, so the liveness check and the status claim are
  # atomic. A concurrent tombstone either commits BEFORE the UPDATE (rows=0,
  # job aborts) or AFTER (the row was already claimed; tombstone wins for
  # subsequent ops, but the job has a coherent claim).
  # ---------------------------------------------------------------------------

  describe "T3-AtomicClaim: status='extracting' claim is a single atomic UPDATE" do
    # SQL spy collects every UPDATE on source_documents that sets status, so
    # we can introspect both the count and the WHERE predicate. Note that AR
    # uses bound parameters — the literal "extracting" does NOT appear in the
    # SQL string. We match on `SET "status" = $N` instead.
    let(:status_update_pattern) { /UPDATE\s+"source_documents"\s+SET\s+"status"\s*=/i }

    def collect_status_updates
      observed = []
      sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |_n, _s, _f, _id, payload|
        sql = payload[:sql]
        observed << sql if sql.is_a?(String) && sql.match?(status_update_pattern)
      end
      begin
        yield
      ensure
        ActiveSupport::Notifications.unsubscribe(sub)
      end
      observed
    end

    # RED — pins the atomic-UPDATE contract. Will FAIL on current code:
    # current impl issues `SELECT ... FOR UPDATE SKIP LOCKED ... WHERE
    # deleted_at IS NULL` (the recheck) followed by `UPDATE source_documents
    # SET status = $1 WHERE id = $2` via `update_column`. After the GREEN fix,
    # there is exactly one UPDATE on status, gated by deleted_at IS NULL.
    #
    # On current code: 2 updates on status path before any failure (one for
    # 'extracting', one for 'completed'), so length != 1. Even just for the
    # 'extracting' claim alone, the current update lacks the deleted_at gate.
    it "issues the status='extracting' claim via UPDATE ... WHERE deleted_at IS NULL" do
      observed = collect_status_updates { described_class.perform_now(source_document.id) }
      # First status mutation must be the 'extracting' claim, gated by deleted_at IS NULL.
      first_status_update = observed.first
      expect(first_status_update).not_to be_nil,
        "expected at least one UPDATE source_documents SET status, got none"
      expect(first_status_update).to match(/deleted_at.*IS NULL/i),
        "expected the first status UPDATE to gate on deleted_at IS NULL " \
        "(atomic claim contract); got: #{first_status_update.inspect}"
    end

    # RED — there must be NO `SELECT ... FOR UPDATE` against source_documents
    # in the perform path once the claim is atomic. Current code issues exactly
    # this lock for the T2 recheck, so this spec FAILS today.
    it "does not issue any SELECT ... FOR UPDATE against source_documents" do
      locked_selects = []
      sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |_n, _s, _f, _id, payload|
        sql = payload[:sql]
        next unless sql.is_a?(String)
        if sql.match?(/SELECT.*FROM\s+"source_documents"/i) && sql.match?(/FOR UPDATE/i)
          locked_selects << sql
        end
      end
      begin
        described_class.perform_now(source_document.id)
      ensure
        ActiveSupport::Notifications.unsubscribe(sub)
      end
      expect(locked_selects).to be_empty,
        "expected no SELECT ... FOR UPDATE on source_documents (the T2 lock is gone), " \
        "got: #{locked_selects.inspect}"
    end

    # RED — pins that the atomic claim is the FIRST mutation on the row for
    # this perform call. Current code issues a `SELECT ... FOR UPDATE SKIP
    # LOCKED ... WHERE deleted_at IS NULL` BEFORE the first UPDATE, so the
    # first UPDATE's gating is irrelevant — it relies on the recheck. After
    # the GREEN fix, no SELECT precedes the atomic UPDATE; the UPDATE itself
    # is the liveness check. Asserting "no SELECT on source_documents before
    # the first UPDATE" pins this ordering contract.
    it "issues the atomic UPDATE before any SELECT against source_documents" do
      events = []
      sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |_n, _s, _f, _id, payload|
        sql = payload[:sql]
        next unless sql.is_a?(String)
        if sql.match?(/SELECT.*FROM\s+"source_documents"/i)
          events << [ :select, sql ]
        elsif sql.match?(status_update_pattern)
          events << [ :update, sql ]
        end
      end
      begin
        described_class.perform_now(source_document.id)
      ensure
        ActiveSupport::Notifications.unsubscribe(sub)
      end
      first_update_idx = events.index { |kind, _| kind == :update }
      expect(first_update_idx).not_to be_nil,
        "no UPDATE on source_documents.status was issued"
      preceding = events.first(first_update_idx)
      preceding_selects = preceding.select { |kind, _| kind == :select }
      expect(preceding_selects).to be_empty,
        "expected NO SELECT on source_documents before the atomic UPDATE " \
        "(the UPDATE itself is the liveness check); got selects: " \
        "#{preceding_selects.map(&:last).inspect}"
    end
  end

  describe "T3-AtomicClaim: doc tombstoned BEFORE perform aborts cleanly" do
    # Regression anchor — this case ALREADY passes on current code (via the
    # initial `SourceDocument.live.find_by` nil-guard). It is included so the
    # GREEN refactor (which removes that guard in favour of the atomic UPDATE)
    # cannot regress this behaviour. Not a strictly-RED spec; documented as
    # such in the RED report.
    before do
      # Tombstone via direct column write rather than `soft_delete!` so the
      # ActiveStorage `file.purge` cascade (which is stubbed in the outer
      # `before` block via receive_message_chain) does not blow up. The job's
      # contract is "see deleted_at IS NOT NULL and abort"; how the row got
      # tombstoned is irrelevant to that contract.
      SourceDocument.where(id: source_document.id).update_all(deleted_at: Time.current)
    end

    it "does not flip status to 'extracting' on the tombstoned row" do
      described_class.perform_now(source_document.id)
      reloaded_status = SourceDocument.where(id: source_document.id).pick(:status)
      expect(reloaded_status).not_to eq("extracting")
    end

    it "does not create a SourceExtraction row" do
      expect {
        described_class.perform_now(source_document.id)
      }.not_to(change { SourceExtraction.where(source_document_id: source_document.id).count })
    end

    it "does not call BrainClient#create_note" do
      described_class.perform_now(source_document.id)
      expect(brain_client).not_to have_received(:create_note)
    end

    it "does not broadcast any ActionCable event" do
      described_class.perform_now(source_document.id)
      expect(ActionCable.server).not_to have_received(:broadcast)
    end

    it "does not raise" do
      expect { described_class.perform_now(source_document.id) }.not_to raise_error
    end
  end

  describe "T3-AtomicClaim: skip-log message names the new abort condition" do
    # RED — the new abort path (UPDATE returning 0 rows) emits a log message
    # with the wording "not live at job entry, skipping" so operators can
    # correlate "no extraction row" with "doc was deleted before claim". The
    # current code emits "tombstoned between find_by and first write" from
    # the FOR UPDATE SKIP LOCKED branch; this spec FAILS today because that
    # wording does not match.
    before do
      # Tombstone via direct column write rather than `soft_delete!` so the
      # ActiveStorage `file.purge` cascade (which is stubbed in the outer
      # `before` block via receive_message_chain) does not blow up. The job's
      # contract is "see deleted_at IS NOT NULL and abort"; how the row got
      # tombstoned is irrelevant to that contract.
      SourceDocument.where(id: source_document.id).update_all(deleted_at: Time.current)
    end

    it "logs 'not live at job entry, skipping' at info level" do
      allow(Rails.logger).to receive(:info).and_call_original
      described_class.perform_now(source_document.id)
      expect(Rails.logger).to have_received(:info)
        .with(a_string_including("not live at job entry, skipping"))
        .at_least(:once)
    end

    it "log message includes the source_document_id for operator correlation" do
      allow(Rails.logger).to receive(:info).and_call_original
      described_class.perform_now(source_document.id)
      expect(Rails.logger).to have_received(:info)
        .with(a_string_including(source_document.id.to_s))
        .at_least(:once)
    end
  end

  # ---------------------------------------------------------------------------
  # nil-guard: soft-deleted or missing source document
  # ---------------------------------------------------------------------------

  describe "when source_document is nil (soft-deleted or never existed)" do
    it "does not raise when source_document_id does not exist" do
      missing_id = SecureRandom.uuid
      expect {
        described_class.perform_now(missing_id, tenant_id: source_document.tenant_id)
      }.not_to raise_error
    end

    it "does not enqueue a retry when the record is missing" do
      missing_id = SecureRandom.uuid
      expect {
        described_class.perform_now(missing_id, tenant_id: source_document.tenant_id)
      }.not_to(change { ActiveJob::Base.queue_adapter.enqueued_jobs.size })
    end
  end

  # ---------------------------------------------------------------------------
  # Idempotency — explicitly NON-idempotent for pending/failed docs
  #
  # Re-enqueuing for the same source_document_id creates a NEW source_extractions
  # row and new Brain notes when the doc is in a re-claimable state (pending or
  # failed). Terminal states (completed, skipped) are protected by R3-H1: the
  # atomic claim WHERE clause gates on status IN ('pending', 'failed'), so a
  # second run on a completed/skipped doc aborts early (rows_claimed == 0).
  # ---------------------------------------------------------------------------

  describe "idempotency (NON-idempotent for failed docs, terminal guard for completed)" do
    it "creates a NEW source_extractions row on a second run when doc is reset to failed" do
      described_class.perform_now(source_document.id)
      # Reset to failed so the second run is re-claimable.
      source_document.update_columns(status: "failed")
      expect {
        described_class.perform_now(source_document.id)
      }.to change { SourceExtraction.where(source_document_id: source_document.id).count }.by(1)
    end

    it "calls BrainClient#create_note 2 times across two re-claimable runs (1 note per run)" do
      described_class.perform_now(source_document.id)
      source_document.update_columns(status: "failed")
      described_class.perform_now(source_document.id)
      expect(brain_client).to have_received(:create_note).exactly(2).times
    end
  end

  # ---------------------------------------------------------------------------
  # Status transitions
  # ---------------------------------------------------------------------------

  describe "status transitions" do
    it "moves source_document.status from pending to extracting at job start" do
      observed_statuses = []
      allow(brain_client).to receive(:create_note) do |_pid, **_kwargs|
        observed_statuses << SourceDocument.find(source_document.id).status
        { "id" => SecureRandom.uuid }
      end
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(observed_statuses).to eq([ "extracting" ])
    end

    it "stamps source_extraction.extractor_version with AUTHOR_ID at creation" do
      # Mutation guard: protects the SourceExtraction#create! call from a
      # regression that drops or mutates extractor_version — without this,
      # a swap to "wrong" would not be caught by any other spec.
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      expect(extraction.extractor_version).to eq("finch-extractor:pass-through:1.0.0")
    end

    it "creates a source_extraction in status: running with started_at set" do
      observed = nil
      allow(brain_client).to receive(:create_note) do |_pid, **_kwargs|
        rec = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
        observed = { status: rec.status, started_at_present: !rec.started_at.nil? }
        { "id" => SecureRandom.uuid }
      end
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(observed).to eq(status: "running", started_at_present: true)
    end

    it "stamps finished_at on the source_extraction when terminal" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      expect(extraction.finished_at).not_to be_nil
    end

    it "moves source_document.status to completed when all notes succeed" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(source_document.reload.status).to eq("completed")
    end
  end

  # ---------------------------------------------------------------------------
  # Broadcast + lifecycle hardening
  # ---------------------------------------------------------------------------

  # Partial-fail surfacing in doc_completed
  describe "doc_completed broadcast includes notes_failed count" do
    context "when the single note succeeds" do
      it "broadcasts doc_completed with notes_created: 1 AND notes_failed: 0" do
        described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
        expect(ActionCable.server).to have_received(:broadcast).with(
          channel_name,
          hash_including(
            event: "doc_completed",
            source_document_id: source_document.id,
            notes_created: 1,
            notes_failed: 0
          )
        )
      end
    end
  end

  # upload_batch_id guard
  describe "upload_batch_id guard" do
    it "raises ConfigurationError when upload_batch_id is blank" do
      source_document.update_column(:upload_batch_id, nil)
      expect { described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id) }
        .to raise_error(SourceDocumentExtractionJob::ConfigurationError, /upload_batch_id/)
    end

    # T3-AtomicClaim regression guard: the atomic UPDATE flips status to
    # 'extracting' BEFORE upload_batch_id is validated. If rescue_from did not
    # drive the document to a terminal status, the row would be stuck in
    # 'extracting' forever after a ConfigurationError. Pin the terminal state.
    it "drives source_document to status='failed' after the ConfigurationError" do
      source_document.update_column(:upload_batch_id, nil)
      begin
        described_class.perform_now(source_document.id)
      rescue SourceDocumentExtractionJob::ConfigurationError
        # rescue_from re-raises after marking failed; swallow for assertions
      end
      expect(source_document.reload.status).to eq("failed")
    end
  end

  # T3-AtomicClaim regression guard: the same intermediate-state risk applies
  # to the tenant_id ConfigurationError. Pin the terminal state.
  describe "tenant_id guard: terminal status after ConfigurationError" do
    it "drives source_document to status='failed' after the tenant_id ConfigurationError" do
      # RLS prevents writing NULL to tenant_id directly (WITH CHECK policy).
      # Stub the attribute on every SourceDocument instance so the job's
      # `tenant_id_for_client` sees nil — this faithfully simulates a legacy
      # row with a missing tenant_id without violating the RLS write policy.
      _ = source_document # force creation before stubbing
      allow_any_instance_of(SourceDocument).to receive(:tenant_id).and_return(nil)
      begin
        described_class.perform_now(source_document.id)
      rescue SourceDocumentExtractionJob::ConfigurationError
        # rescue_from re-raises after marking failed; swallow for assertions
      end
      # Reload via raw query to bypass the tenant_id stub on the model
      status = ActiveRecord::Base.connection.select_value(
        "SELECT status FROM source_documents WHERE id = '#{source_document.id}'"
      )
      expect(status).to eq("failed")
    end
  end

  # rescue_from must not clobber completed extraction
  describe "rescue_from does not clobber completed extraction" do
    context "when a post-finalize side effect raises after extraction is marked completed" do
      before do
        # Intercept the doc_completed broadcast specifically and raise after
        # finalize() has already written status: "completed" to the DB.
        # We need to let the doc_extracting broadcast pass and then raise on
        # doc_completed — that simulates a downstream broadcast failure.
        call_count = 0
        allow(ActionCable.server).to receive(:broadcast) do |_channel, payload|
          call_count += 1
          raise RuntimeError, "cable server unavailable" if payload[:event] == "doc_completed"
        end
      end

      it "does not rewrite source_extraction.status from 'completed' to 'failed'" do
        begin
          described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
        rescue RuntimeError
          # rescue_from re-raises; swallow here to assert DB state
        end
        extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
        expect(extraction.status).to eq("completed")
      end
    end
  end

  # handle_extractor_failure with nil @source_extraction
  describe "nil @source_extraction does not leave source_document stuck in 'extracting'" do
    context "when SourceExtraction.create! fails after source_document is set to 'extracting'" do
      before do
        allow(SourceExtraction).to receive(:create!).and_raise(ActiveRecord::StatementInvalid, "DB timeout")
      end

      it "marks source_document status='failed' even with no extraction row" do
        begin
          described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
        rescue ActiveRecord::StatementInvalid
          # rescue_from re-raises; swallow
        end
        expect(source_document.reload.status).to eq("failed")
      end

      it "broadcasts doc_failed even with no extraction row" do
        begin
          described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
        rescue ActiveRecord::StatementInvalid
          # rescue_from re-raises; swallow
        end
        expect(ActionCable.server).to have_received(:broadcast).with(
          channel_name,
          hash_including(event: "doc_failed", source_document_id: source_document.id)
        )
      end
    end
  end

  # Error message sanitization
  describe "error sanitization — sensitive API details not leaked" do
    # Simulates an error whose #message embeds a URL, status code, and
    # response body (typical SDK error format).
    let(:raw_api_message) do
      "Error code: 401 - {\"type\":\"error\",\"error\":{\"type\":\"authentication_error\"," \
        "\"message\":\"invalid x-api-key\"}} (POST https://api.anthropic.com/v1/messages, " \
        "Authorization: Bearer secret-token-abc)"
    end

    let(:extraction) do
      SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
    end

    before do
      allow_any_instance_of(SourceDocument).to receive_message_chain(:file, :download)
        .and_raise(StandardError, raw_api_message)
      begin
        described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      rescue StandardError
        # rescue_from re-raises; swallow
      end
    end

    it "doc_failed broadcast does not include the raw Anthropic API URL" do
      expect(ActionCable.server).to have_received(:broadcast).with(
        channel_name,
        hash_including(event: "doc_failed", source_document_id: source_document.id)
      ) do |_ch, payload|
        summary = payload[:error_summary] || payload["error_summary"]
        expect(summary).not_to include("https://api.anthropic.com")
      end
    end

    it "doc_failed broadcast does not include the raw Bearer token" do
      expect(ActionCable.server).to have_received(:broadcast).with(
        channel_name,
        hash_including(event: "doc_failed", source_document_id: source_document.id)
      ) do |_ch, payload|
        summary = payload[:error_summary] || payload["error_summary"]
        expect(summary).not_to include("secret-token-abc")
      end
    end

    it "error_payload[:fatal] persists a sanitized summary, not the raw API response body" do
      fatal = extraction.error_payload && (extraction.error_payload["fatal"] || extraction.error_payload[:fatal])
      expect(fatal).to be_a(String)
      expect(fatal).not_to include("https://api.anthropic.com")
      expect(fatal).not_to include("secret-token-abc")
    end
  end

  # Action Cable subscribe race documented in locked contract comment
  describe "locked contract documents doc_extracting subscribe race" do
    it "job source file documents that pxnu must initialize from source_documents.status on subscribe" do
      source = File.read(Rails.root.join("app/jobs/source_document_extraction_job.rb"))
      expect(source).to(
        match(/initialize.*from.*source_documents\.status/i)
          .or(match(/doc_extracting.*may.*fire.*before.*subscriber/i))
      )
    end
  end

  # ---------------------------------------------------------------------------
  # Input guards + pass-through edge cases
  # ---------------------------------------------------------------------------

  # Title fallback when frontmatter title is missing
  describe "title fallback to File.basename when no frontmatter title" do
    it "uses File.basename(filename, '.*') when yaml_frontmatter has no title" do
      doc = create(
        :source_document,
        project_id: project_id, upload_batch_id: upload_batch_id,
        filename: "my-notes.md", relative_path: "my-notes.md",
        byte_size: doc_body.bytesize,
        yaml_frontmatter: { "author" => "Conn" }
      )
      described_class.perform_now(doc.id, tenant_id: doc.tenant_id)
      expect(brain_client).to have_received(:create_note)
        .with(anything, hash_including(title: "my-notes"))
    end

    it "uses File.basename(filename, '.*') when yaml_frontmatter is nil" do
      doc = create(
        :source_document,
        project_id: project_id, upload_batch_id: upload_batch_id,
        filename: "readme.md", relative_path: "readme.md",
        byte_size: doc_body.bytesize,
        yaml_frontmatter: nil
      )
      described_class.perform_now(doc.id, tenant_id: doc.tenant_id)
      expect(brain_client).to have_received(:create_note)
        .with(anything, hash_including(title: "readme"))
    end
  end

  # Pass-through body must have YAML frontmatter delimiters stripped
  describe "pass-through strips YAML frontmatter block from note body" do
    let(:body_with_fm) do
      "---\ntitle: Stripped Title\ntype: ConceptNote\n---\n\n# Real Content\n\nBody here.\n"
    end

    let(:pass_through_doc) do
      create(
        :source_document,
        project_id: project_id, upload_batch_id: upload_batch_id,
        filename: "strip.md", relative_path: "strip.md",
        byte_size: body_with_fm.bytesize,
        yaml_frontmatter: { "title" => "Stripped Title" }
      )
    end

    before do
      allow_any_instance_of(SourceDocument).to receive_message_chain(:file, :download).and_return(body_with_fm)
    end

    it "does not send frontmatter delimiters (---) in the note body" do
      described_class.perform_now(pass_through_doc.id, tenant_id: pass_through_doc.tenant_id)
      expect(brain_client).to have_received(:create_note) do |_pid, **kw|
        expect(kw[:body]).not_to match(/\A---\n/)
        expect(kw[:body]).not_to include("title: Stripped Title")
      end
    end

    it "includes the content after the frontmatter block in the note body" do
      described_class.perform_now(pass_through_doc.id, tenant_id: pass_through_doc.tenant_id)
      expect(brain_client).to have_received(:create_note) do |_pid, **kw|
        expect(kw[:body]).to include("Real Content")
        expect(kw[:body]).to include("Body here.")
      end
    end
  end

  # File.dirname "." converted to "" for root-level relative_path
  describe "frontmatter.path is empty string for root-level files" do
    it "is empty string when relative_path has no directory component" do
      doc = create(
        :source_document,
        project_id: project_id, upload_batch_id: upload_batch_id,
        filename: "readme.md", relative_path: "readme.md",
        byte_size: doc_body.bytesize
      )
      described_class.perform_now(doc.id, tenant_id: doc.tenant_id)
      expect(brain_client).to have_received(:create_note).at_least(:once) do |_pid, **kw|
        path_val = kw[:frontmatter]["path"] || kw[:frontmatter][:path]
        expect(path_val).to eq("")
      end
    end

    it "is the directory portion for nested relative_path" do
      doc = create(
        :source_document,
        project_id: project_id, upload_batch_id: upload_batch_id,
        filename: "bar.md", relative_path: "ideas/foo/bar.md",
        byte_size: doc_body.bytesize
      )
      described_class.perform_now(doc.id, tenant_id: doc.tenant_id)
      expect(brain_client).to have_received(:create_note).at_least(:once) do |_pid, **kw|
        path_val = kw[:frontmatter]["path"] || kw[:frontmatter][:path]
        expect(path_val).to eq("ideas/foo")
      end
    end
  end

  # Pin the fail-fast tenant-validation branches at job entry. The job runs
  # outside the request cycle so it must validate tenant_id itself before
  # any DB query (RLS makes SourceDocument.find fail-closed when
  # app.tenant_id is unset, so a bogus tenant_id must blow up loudly
  # rather than masquerade as "no rows").
  describe "tenant_id validation at job entry" do
    # Validation is delegated to ApplicationJob#wrap_in_tenant_context, which
    # rejects malformed UUIDs up-front with MissingTenantError before any
    # Tenant.find / SourceDocument.find runs. The behavioral invariant we
    # care about is that no extraction work happens.
    it "does not invoke the extractor when tenant_id has an invalid UUID format" do
      original_status = source_document.status
      ActsAsTenant.without_tenant do
        expect {
          described_class.perform_now(source_document.id, tenant_id: "not-a-uuid")
        }.not_to raise_error
      end
      expect(brain_client).not_to have_received(:create_note)
      expect(SourceExtraction.where(source_document_id: source_document.id)).to be_empty
      expect(source_document.reload.status).to eq(original_status)
    end

    # MissingTenantError is raised by ApplicationJob#wrap_in_tenant_context and
    # eventually settles into discard_on at the parent. Whether perform_now
    # re-raises or swallows depends on rescue-handler resolution order. The
    # invariant we care about is behavioral: BrainClient is never invoked
    # and the document's status is unchanged.
    it "does not invoke the extractor when tenant_id is the empty string and no current_tenant" do
      original_status = source_document.status
      ActsAsTenant.without_tenant do
        expect {
          described_class.perform_now(source_document.id, tenant_id: "")
        }.not_to raise_error
      end
      expect(brain_client).not_to have_received(:create_note)
      expect(source_document.reload.status).to eq(original_status)
    end

    it "does not invoke the extractor when tenant_id is nil and no current_tenant" do
      original_status = source_document.status
      ActsAsTenant.without_tenant do
        expect {
          described_class.perform_now(source_document.id, tenant_id: nil)
        }.not_to raise_error
      end
      expect(brain_client).not_to have_received(:create_note)
      expect(source_document.reload.status).to eq(original_status)
    end
  end

  # Job loads source_document via SourceDocument.find (fresh, not stale)
  describe "fresh SourceDocument.find_by at job entry" do
    it "calls SourceDocument.find_by with the provided id argument" do
      # The job uses find_by(id: source_document_id) after the atomic claim so
      # a hard-deleted doc (RecordNotFound from find) is handled gracefully.
      # The contract under test is that the provided id is what's looked up —
      # not the call count.
      allow(SourceDocument).to receive(:find_by).and_call_original
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(SourceDocument).to have_received(:find_by).with(id: source_document.id).at_least(:once)
    end
  end

  # error_record_for helper contracts
  describe "error_record_for returns expected hash shape" do
    let(:job) { described_class.new }
    let(:note) { { title: "Test Note", body: "body", type: "ce:Note", aliases: [] } }

    it "returns title from the note" do
      error = BrainClient::ServerError.new("internal error", upstream_status: 500)
      record = job.send(:error_record_for, note, error)
      expect(record["title"]).to eq("Test Note")
    end

    it "returns the error message in 'error' key" do
      error = BrainClient::ServerError.new("internal error", upstream_status: 500)
      record = job.send(:error_record_for, note, error)
      expect(record["error"]).to eq("internal error")
    end

    it "returns upstream_status for BrainClient::ServerError (5xx)" do
      error = BrainClient::ServerError.new("upstream 500", upstream_status: 500)
      record = job.send(:error_record_for, note, error)
      expect(record["brain_status"]).to eq(500)
    end

    it "returns upstream_status for BrainClient::ValidationError (4xx)" do
      error = BrainClient::ValidationError.new("title is required", upstream_status: 400)
      record = job.send(:error_record_for, note, error)
      expect(record["brain_status"]).to eq(400)
    end

    it "returns nil brain_status for parent BrainClient::UpstreamError (no status)" do
      error = BrainClient::UpstreamError.new("connection refused", upstream_status: nil)
      record = job.send(:error_record_for, note, error)
      expect(record["brain_status"]).to be_nil
    end

    it "returns a hash with exactly the keys :title, :error, :brain_status" do
      error = BrainClient::ServerError.new("err", upstream_status: 503)
      record = job.send(:error_record_for, note, error)
      expect(record.keys).to contain_exactly("title", "error", "brain_status")
    end
  end

  # Structured Rails.logger.error when ALL notes for a doc fail
  describe "structured log on all-notes failure" do
    before do
      allow(brain_client).to receive(:create_note)
        .and_raise(BrainClient::ValidationError.new("invalid", upstream_status: 400))
      allow(Rails.logger).to receive(:error).and_call_original
    end

    it "logs a structured error message when all notes fail to persist" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(Rails.logger).to have_received(:error).with(/all .* notes failed/i).at_least(:once)
    end

    it "structured log includes source_document_id" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expect(Rails.logger).to have_received(:error)
        .with(a_string_including(source_document.id.to_s)).at_least(:once)
    end
  end

  # ---------------------------------------------------------------------------
  # sauce-pc5f — BrainClient::TenantMismatch raised from BrainClient layer
  #
  # The per-note create flow today rescues UpstreamError, which catches
  # TenantMismatch by MRO. After re-parent (TenantMismatch < StandardError),
  # the existing UpstreamError rescue no longer covers it; an explicit
  # `rescue BrainClient::TenantMismatch` must be added at create_note_with_retry
  # so the job:
  #   (a) returns the same {ok: false, error_record: ...} shape as the
  #       UpstreamError branch (preserves per-note bookkeeping)
  #   (b) emits a structured ERROR log line via the shared telemetry helper
  #       so on-call can distinguish identity skew from generic outages.
  #
  # Also pins the safe_error_summary redaction: even after re-parent, the
  # method must produce the demodulized `TenantMismatch: status=200` shape
  # (NOT the raw error.message containing tenant UUIDs).
  # ---------------------------------------------------------------------------
  describe "sauce-pc5f — BrainClient::TenantMismatch on single note" do
    let(:mismatch_message) do
      "tenant echo absent or mismatched (expected: #{source_document.tenant_id}, got: \"00000000-0000-0000-0000-000000000099\")"
    end

    before do
      allow(brain_client).to receive(:create_note)
        .and_raise(BrainClient::TenantMismatch.new(mismatch_message, upstream_status: 200))
    end

    it "captures the TenantMismatch in error_payload[:notes]" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      notes_errors = extraction.error_payload && (extraction.error_payload["notes"] || extraction.error_payload[:notes])
      expect(notes_errors).to be_an(Array)
      expect(notes_errors.length).to eq(1)
    end

    it "marks extraction failed with note_count=0 (single note failed)" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      expect(extraction.status).to eq("failed")
      expect(extraction.note_count).to eq(0)
    end

    it "does NOT propagate TenantMismatch to rescue_from (no fatal marker)" do
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last
      fatal = extraction.error_payload && (extraction.error_payload["fatal"] || extraction.error_payload[:fatal])
      expect(fatal).to be_nil
    end

    it "emits the structured TenantMismatch ERROR log line including source_document= and project=" do
      allow(Rails.logger).to receive(:error).and_call_original
      described_class.perform_now(source_document.id, tenant_id: source_document.tenant_id)
      expected_log_suffix = "account= tenant=#{source_document.tenant_id} source_document=#{source_document.id} project=#{project_id}"
      expect(Rails.logger).to have_received(:error).with(
        a_string_matching(/\A\[BrainClient\] TenantMismatch: .*#{Regexp.escape(expected_log_suffix)}\z/)
      ).at_least(:once)
    end
  end

  # Regression guard — see sauce-pc5f. After re-parent, safe_error_summary
  # must continue to produce the demodulized redacted form for TenantMismatch
  # (NOT the raw error.message, which leaks tenant UUIDs into error_payload).
  describe "safe_error_summary — TenantMismatch is redacted to demodulized status form" do
    it "returns 'TenantMismatch: status=200' for a TenantMismatch error (no raw UUIDs)" do
      error = BrainClient::TenantMismatch.new(
        "tenant echo absent or mismatched (expected: aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee, got: \"ffffffff-ffff-ffff-ffff-ffffffffffff\")",
        upstream_status: 200
      )
      job = described_class.new
      summary = job.send(:safe_error_summary, error)
      expect(summary).to eq("TenantMismatch: status=200")
    end

    it "does NOT include the raw expected/got UUIDs in the summary" do
      error = BrainClient::TenantMismatch.new(
        "tenant echo absent or mismatched (expected: aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee, got: \"ffffffff-ffff-ffff-ffff-ffffffffffff\")",
        upstream_status: 200
      )
      job = described_class.new
      summary = job.send(:safe_error_summary, error)
      expect(summary).not_to include("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
      expect(summary).not_to include("ffffffff-ffff-ffff-ffff-ffffffffffff")
    end

    # Negative case: a sibling UpstreamError subclass must NOT collide with
    # the TenantMismatch branch — the case-when in safe_error_summary still
    # demodulizes a ValidationError under the UpstreamError clause, proving
    # the new `when BrainClient::TenantMismatch, BrainClient::UpstreamError`
    # ordering does not accidentally relabel everything as TenantMismatch.
    it "returns 'ValidationError: status=400' for a ValidationError (proves clause does not collide with TenantMismatch)" do
      error = BrainClient::ValidationError.new("bad input", upstream_status: 400)
      job = described_class.new
      expect(job.send(:safe_error_summary, error)).to eq("ValidationError: status=400")
    end
  end


  # MissingTenantError is raised by ApplicationJob#wrap_in_tenant_context when
  # the job has no resolvable tenant context. ApplicationJob registers
  # `discard_on MissingTenantError` so Solid Queue must NOT retry these jobs —
  # they are programming errors, not transient failures.
  #
  # However, SDE registers `rescue_from StandardError` (lines 98-101) which is
  # checked first in Rails 8's reverse-registration handler lookup. Because
  # MissingTenantError IS-A StandardError, the SDE handler currently
  # intercepts it: it calls handle_extractor_failure (which logs an error
  # against a nil @source_document, producing noise) and then re-raises,
  # bypassing the parent's discard_on and causing Solid Queue to retry.
  #
  # The contract these specs pin:
  #   1. SDE must NOT invoke handle_extractor_failure for MissingTenantError.
  #   2. perform_now must NOT raise — the parent's discard_on must swallow it.
  #   3. No "[SourceDocumentExtractionJob]" error log line is produced.
  #
  # Findings #1 (HIGH, critic), #18 (HIGH, security), #19 (MEDIUM, security).
  describe "MissingTenantError propagation through rescue chain" do
    it "does not invoke handle_extractor_failure when wrap_in_tenant_context raises MissingTenantError" do
      job = described_class.new(SecureRandom.uuid)
      allow(described_class).to receive(:new).and_return(job)
      allow(job).to receive(:handle_extractor_failure)

      ActsAsTenant.without_tenant do
        begin
          job.perform_now
        rescue ApplicationJob::MissingTenantError
          # If this fires, the contract is broken — see expectation below.
        end
      end

      expect(job).not_to have_received(:handle_extractor_failure)
    end

    it "perform_now does not raise — parent discard_on MissingTenantError handles it" do
      # Mutation guard: also pin that SourceDocument.find is NEVER called when
      # the tenant context is missing. The discard must fire from the parent
      # around_perform BEFORE perform_extraction runs. If a future refactor
      # moves tenant validation INSIDE perform_extraction, the DB would be
      # hit on tenant-less jobs — this assertion catches that drift.
      allow(SourceDocument).to receive(:find)

      ActsAsTenant.without_tenant do
        expect {
          described_class.perform_now(SecureRandom.uuid)
        }.not_to raise_error
      end

      expect(SourceDocument).not_to have_received(:find)
    end

    it "registers discard_on MissingTenantError AFTER rescue_from StandardError so reverse-lookup finds the discard first" do
      # Mutation guard against class-body reordering. ActiveSupport::Rescuable
      # iterates rescue_handlers via reverse_each — last registered wins. If a
      # future maintainer moves `discard_on MissingTenantError` ABOVE
      # `rescue_from StandardError` on SourceDocumentExtractionJob (e.g. to
      # group all discard_on calls at the top per Rails convention),
      # MissingTenantError would be intercepted by the noisy StandardError
      # handler. The behavioral specs above would catch the regression, but
      # this assertion makes the failure mode obvious in the failure message.
      classes = described_class.rescue_handlers.map { |klass, _, _| klass }
      # rindex: the parent ApplicationJob also registers MissingTenantError at
      # an earlier index; we want the LAST registration — the SDE-level one —
      # to be after StandardError.
      std_idx     = classes.index("StandardError")
      missing_idx = classes.rindex("ApplicationJob::MissingTenantError")

      expect(std_idx).not_to be_nil, "rescue_from StandardError must be registered"
      expect(missing_idx).not_to be_nil,
        "discard_on ApplicationJob::MissingTenantError must be registered"
      expect(missing_idx).to be > std_idx,
        "discard_on MissingTenantError must be re-declared AFTER rescue_from StandardError " \
        "on SourceDocumentExtractionJob so reverse_each finds the discard handler first " \
        "(actual order: #{classes.inspect})"

      # Also assert SDE re-declares the discard on top of the parent's. If a
      # maintainer deletes the SDE-level discard_on thinking the parent is
      # sufficient, only one registration remains and reverse_each finds
      # StandardError first — re-introducing the bug.
      missing_count = classes.count("ApplicationJob::MissingTenantError")
      expect(missing_count).to be >= 2,
        "SDE must re-declare discard_on MissingTenantError on top of the parent's; " \
        "found only #{missing_count} registration(s)"
    end

    it "does not write a [SourceDocumentExtractionJob] error log line for MissingTenantError" do
      allow(Rails.logger).to receive(:error)

      ActsAsTenant.without_tenant do
        begin
          described_class.perform_now(SecureRandom.uuid)
        rescue ApplicationJob::MissingTenantError
          # see propagation spec above
        end
      end

      expect(Rails.logger).not_to have_received(:error).with(a_string_including("[SourceDocumentExtractionJob]"))
    end
  end

  # ---------------------------------------------------------------------------
  # R3-H1 — Status guard on atomic claim
  #
  # Bug: the current atomic UPDATE has no status filter. A re-enqueued job
  # against a completed, skipped, or failed doc silently flips status back to
  # 'extracting' and re-runs the full pipeline.
  #
  # Fix: add `status: %w[pending failed]` to the WHERE clause so only pending
  # and failed docs can be claimed.
  # ---------------------------------------------------------------------------
  describe "R3-H1: status guard on atomic claim" do
    # Reuse the SQL spy pattern from T3-AtomicClaim (around line 1005).
    let(:status_update_pattern) { /UPDATE\s+"source_documents"\s+SET\s+"status"\s*=/i }

    def collect_status_updates_h1
      observed = []
      sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |_n, _s, _f, _id, payload|
        sql = payload[:sql]
        observed << sql if sql.is_a?(String) && sql.match?(status_update_pattern)
      end
      begin
        yield
      ensure
        ActiveSupport::Notifications.unsubscribe(sub)
      end
      observed
    end

    context "when source_document is already completed" do
      before do
        SourceDocument.where(id: source_document.id).update_all(status: "completed")
      end

      it "does not flip status to 'extracting' at any point during perform" do
        # Capture the status inside create_note stub — if status was
        # flipped to 'extracting', it will be visible here even if finalize
        # restores it to 'completed'. If the guard is absent, this will
        # observe 'extracting'. With the guard, perform aborts before calling
        # create_note, so this block never runs and observed_status stays nil.
        observed_status = nil
        allow(brain_client).to receive(:create_note) do |_pid, **_kwargs|
          observed_status = SourceDocument.where(id: source_document.id).pick(:status)
          { "id" => SecureRandom.uuid }
        end
        described_class.perform_now(source_document.id)
        expect(observed_status).to be_nil,
          "expected job to abort before calling BrainClient on a 'completed' " \
          "doc (status guard missing); create_note was called and saw status=#{observed_status.inspect}"
      end

      it "does not create a new SourceExtraction row" do
        expect {
          described_class.perform_now(source_document.id)
        }.not_to(change { SourceExtraction.where(source_document_id: source_document.id).count })
      end

      it "does not broadcast any ActionCable event" do
        described_class.perform_now(source_document.id)
        expect(ActionCable.server).not_to have_received(:broadcast)
      end

      it "does not call BrainClient" do
        described_class.perform_now(source_document.id)
        expect(brain_client).not_to have_received(:create_note)
      end
    end

    context "when source_document is already skipped" do
      before do
        SourceDocument.where(id: source_document.id).update_all(status: "skipped")
      end

      it "does not flip status back to 'extracting'" do
        described_class.perform_now(source_document.id)
        expect(source_document.reload.status).to eq("skipped")
      end

      it "does not create a new SourceExtraction row" do
        expect {
          described_class.perform_now(source_document.id)
        }.not_to(change { SourceExtraction.where(source_document_id: source_document.id).count })
      end

      it "does not broadcast any ActionCable event" do
        described_class.perform_now(source_document.id)
        expect(ActionCable.server).not_to have_received(:broadcast)
      end

      it "does not call BrainClient" do
        described_class.perform_now(source_document.id)
        expect(brain_client).not_to have_received(:create_note)
      end

      it "leaves status as 'skipped' after perform" do
        described_class.perform_now(source_document.id)
        final_status = SourceDocument.where(id: source_document.id).pick(:status)
        expect(final_status).to eq("skipped")
      end
    end

    context "when source_document is failed (intentionally re-claimable)" do
      before do
        SourceDocument.where(id: source_document.id).update_all(status: "failed")
      end

      it "flips status to 'extracting' (failed docs are re-claimable)" do
        # The spec observes the status mid-job (inside create_note)
        # to catch the in-flight state, not the terminal state after finalize.
        observed_status = nil
        allow(brain_client).to receive(:create_note) do |_pid, **_kwargs|
          observed_status = SourceDocument.find(source_document.id).status
          { "id" => SecureRandom.uuid }
        end
        described_class.perform_now(source_document.id)
        expect(observed_status).to eq("extracting")
      end

      it "creates a new SourceExtraction row" do
        expect {
          described_class.perform_now(source_document.id)
        }.to change { SourceExtraction.where(source_document_id: source_document.id).count }.by(1)
      end

      it "calls BrainClient (pipeline runs fully)" do
        described_class.perform_now(source_document.id)
        expect(brain_client).to have_received(:create_note).at_least(:once)
      end
    end

    # Pins the presence of "extracting" in the WHERE allow-list. If a future
    # engineer drops it (assuming "extracting" is a typo or always-current
    # status), a job that crashed mid-flight and left status="extracting"
    # would be permanently un-claimable on re-enqueue.
    context "when source_document is already extracting (mid-flight crash recovery)" do
      before do
        SourceDocument.where(id: source_document.id).update_all(status: "extracting")
      end

      it "re-claims the doc and runs the full pipeline (extracting is in the allow-list)" do
        described_class.perform_now(source_document.id)
        expect(brain_client).to have_received(:create_note).at_least(:once)
      end

      it "creates a new SourceExtraction row on re-claim" do
        expect {
          described_class.perform_now(source_document.id)
        }.to change { SourceExtraction.where(source_document_id: source_document.id).count }.by(1)
      end
    end

    context "when source_document is pending (regression anchor — happy path)" do
      # source_document is already 'pending' from shared let. This anchor
      # verifies the guard does not break the normal flow.

      it "flips status to 'extracting' mid-job" do
        observed_status = nil
        allow(brain_client).to receive(:create_note) do |_pid, **_kwargs|
          observed_status = SourceDocument.find(source_document.id).status
          { "id" => SecureRandom.uuid }
        end
        described_class.perform_now(source_document.id)
        expect(observed_status).to eq("extracting")
      end

      it "creates a SourceExtraction row" do
        expect {
          described_class.perform_now(source_document.id)
        }.to change { SourceExtraction.where(source_document_id: source_document.id).count }.by(1)
      end

      it "broadcasts doc_completed after a successful run" do
        described_class.perform_now(source_document.id)
        expect(ActionCable.server).to have_received(:broadcast)
          .with(anything, hash_including(event: "doc_completed"))
          .once
      end
    end

    context "SQL WHERE clause pins the status guard" do
      # Verifies that the atomic UPDATE's WHERE clause includes both
      # `deleted_at IS NULL` AND a status filter (binding the guard in SQL, not
      # in application code that could be bypassed).
      it "includes deleted_at IS NULL in the claim UPDATE" do
        observed = collect_status_updates_h1 { described_class.perform_now(source_document.id) }
        first = observed.first
        expect(first).not_to be_nil,
          "expected at least one UPDATE source_documents SET status, got none"
        expect(first).to match(/deleted_at.*IS NULL/i),
          "expected atomic claim UPDATE to gate on deleted_at IS NULL; got: #{first.inspect}"
      end

      it "includes a status filter in the WHERE clause of the claim UPDATE" do
        observed = collect_status_updates_h1 { described_class.perform_now(source_document.id) }
        first = observed.first
        expect(first).not_to be_nil,
          "expected at least one UPDATE source_documents SET status, got none"
        # After the fix, the WHERE clause must bind the allowed statuses.
        # The SQL uses bound parameters ($N) so literal values don't appear.
        # We isolate the WHERE clause and check it contains a "status" predicate
        # (e.g. `"status" IN ($2, $3)` or `"status" = $2`).
        # The SET clause (`SET "status" = $1`) must NOT be mistaken for a WHERE filter.
        where_clause = first.split(/\bWHERE\b/i, 2).last.to_s
        expect(where_clause).to match(/"status"\s*(=|IN)/i),
          "expected the WHERE clause of the atomic claim UPDATE to include a " \
          "status filter (e.g. `\"status\" IN ($2, $3)` or `\"status\" = $2`); " \
          "WHERE clause was: #{where_clause.inspect}; full SQL: #{first.inspect}"
      end
    end
  end

  # ---------------------------------------------------------------------------
  # R3-H2 — doc_failed broadcast fires when upload_batch_id is blank
  #
  # Bug: @channel_name is assigned AFTER the upload_batch_id validation check.
  # When upload_batch_id is blank, ConfigurationError is raised before
  # @channel_name is set. handle_extractor_failure guards broadcast behind
  # `if @channel_name`, so no doc_failed event is ever broadcast.
  #
  # Fix: move @channel_name assignment to immediately after the find, before
  # the validation.
  # ---------------------------------------------------------------------------
  describe "R3-H2: doc_failed broadcast fires when upload_batch_id is blank" do
    let(:doc_no_batch) do
      create(
        :source_document,
        project_id:      project_id,
        upload_batch_id: nil,
        filename:        "ideas/no-batch.md",
        relative_path:   "ideas/no-batch.md",
        byte_size:       100,
        status:          "pending"
      )
    end

    it "broadcasts doc_failed when upload_batch_id is nil" do
      allow(ActionCable.server).to receive(:broadcast)
      begin
        described_class.perform_now(doc_no_batch.id)
      rescue SourceDocumentExtractionJob::ConfigurationError
        # rescue_from re-raises; swallow for assertion
      end
      expect(ActionCable.server).to have_received(:broadcast)
        .with(anything, hash_including(event: "doc_failed"))
        .once
    end

    # Pins that @channel_name is computed from the doc's project_id+upload_batch_id
    # at the moment of broadcast — even though upload_batch_id is nil here, the
    # channel_name string must still be a well-formed
    # "project_upload_progress:<project_id>:" (trailing empty segment).
    # Mutation guarded: someone setting `@channel_name = "wrong"` or hard-coding
    # a placeholder still passes the previous have_received(anything) assertion.
    it "broadcasts on the project_upload_progress channel keyed by project_id" do
      allow(ActionCable.server).to receive(:broadcast)
      begin
        described_class.perform_now(doc_no_batch.id)
      rescue SourceDocumentExtractionJob::ConfigurationError
        nil
      end
      expect(ActionCable.server).to have_received(:broadcast)
        .with(a_string_starting_with("project_upload_progress:#{project_id}:"), anything)
        .once
    end

    it "broadcast payload includes the source_document_id and a non-empty error_summary" do
      captured = nil
      allow(ActionCable.server).to receive(:broadcast) do |_channel, payload|
        captured = payload
      end
      begin
        described_class.perform_now(doc_no_batch.id)
      rescue SourceDocumentExtractionJob::ConfigurationError
        nil
      end
      expect(captured).to include(
        event: "doc_failed",
        source_document_id: doc_no_batch.id
      )
      expect(captured[:error_summary]).to be_a(String).and(be_present)
    end

    it "sets source_document status to 'failed' after blank upload_batch_id" do
      begin
        described_class.perform_now(doc_no_batch.id)
      rescue SourceDocumentExtractionJob::ConfigurationError
        nil
      end
      expect(doc_no_batch.reload.status).to eq("failed")
    end

    it "raises ConfigurationError when upload_batch_id is blank" do
      expect { described_class.perform_now(doc_no_batch.id) }
        .to raise_error(SourceDocumentExtractionJob::ConfigurationError)
    end

    context "when upload_batch_id is empty string" do
      let(:doc_empty_batch) do
        create(
          :source_document,
          project_id:      project_id,
          upload_batch_id: "",
          filename:        "ideas/empty-batch.md",
          relative_path:   "ideas/empty-batch.md",
          byte_size:       100,
          status:          "pending"
        )
      end

      it "broadcasts doc_failed when upload_batch_id is empty string" do
        allow(ActionCable.server).to receive(:broadcast)
        begin
          described_class.perform_now(doc_empty_batch.id)
        rescue SourceDocumentExtractionJob::ConfigurationError
          nil
        end
        expect(ActionCable.server).to have_received(:broadcast)
          .with(anything, hash_including(event: "doc_failed"))
          .once
      end
    end
  end

  # ---------------------------------------------------------------------------
  # R3-M3 — hard-deleted doc after claim is discarded cleanly
  #
  # Bug: after the atomic UPDATE claims the row, the job calls
  # SourceDocument.find(source_document_id). If the row was hard-deleted
  # between the UPDATE and the find, ActiveRecord::RecordNotFound is raised.
  # This falls into rescue_from StandardError, which re-raises, causing Solid
  # Queue to retry a job that can never succeed.
  #
  # Fix: replace find with find_by + nil guard — if nil, log a structured
  # warning and return early (discard the job).
  # ---------------------------------------------------------------------------
  describe "R3-M3: hard-deleted doc after claim is discarded cleanly" do
    # Simulate the hard-delete race: create the doc so the atomic UPDATE can
    # claim it (rows_claimed == 1), then stub find_by to return nil so the
    # subsequent load simulates the row having been hard-deleted.
    before do
      # Ensure the doc exists so the UPDATE claims it.
      source_document
      allow(SourceDocument).to receive(:find_by).with(id: source_document.id).and_return(nil)
    end

    it "does not raise when source_document disappears after the atomic claim" do
      expect { described_class.perform_now(source_document.id) }.not_to raise_error
    end

    it "does not create a SourceExtraction row when source_document is nil after claim" do
      expect {
        described_class.perform_now(source_document.id)
      }.not_to(change { SourceExtraction.where(source_document_id: source_document.id).count })
    end

    it "does not broadcast any ActionCable event when source_document is nil after claim" do
      described_class.perform_now(source_document.id)
      expect(ActionCable.server).not_to have_received(:broadcast)
    end

    it "logs a structured warning that includes the source_document_id" do
      allow(Rails.logger).to receive(:warn).and_call_original
      described_class.perform_now(source_document.id)
      expect(Rails.logger).to have_received(:warn)
        .with(a_string_including(source_document.id.to_s))
        .at_least(:once)
    end

    # Pins the structured-log tag so a future change like
    # `Rails.logger.warn(source_document_id.to_s)` (which technically passes
    # the previous spec) does not silently strip the job-class context that
    # makes the line greppable in production logs.
    it "logs a warning tagged with the job class name for log-grepping" do
      allow(Rails.logger).to receive(:warn).and_call_original
      described_class.perform_now(source_document.id)
      expect(Rails.logger).to have_received(:warn)
        .with(a_string_including("SourceDocumentExtractionJob"))
        .at_least(:once)
    end
  end
end
