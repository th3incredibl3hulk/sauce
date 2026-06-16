require "rails_helper"

# Live integration smoke for the extraction pipeline.
# Gated by BIRD_INTEGRATION=1 and a non-empty ANTHROPIC_API_KEY.
#
# This spec hits the real Anthropic API and stubs BrainClient — the goal is to
# prove that ClaudeExtractor + the structured-tool-use prompt actually return
# parsable, schema-conformant notes against the live model. Brain integration
# is already covered separately by mcp_proxy_smoke_spec.rb.
#
#   cd ship/bird && \
#     BIRD_INTEGRATION=1 ANTHROPIC_API_KEY=<key> \
#     bundle exec rspec spec/integration/uhvo_extraction_smoke_spec.rb
#
# Costs ~Haiku-tier tokens per run (one short doc, ~2k input + a few hundred
# output). Why this exists alongside the unit specs: the unit specs prove the
# response-parsing logic against fabricated SDK doubles; this one proves the
# locked prompt + tool schema actually elicit conformant output from the live
# model.

# rubocop:disable RSpec/MultipleMemoizedHelpers, RSpec/SpecFilePathFormat
# RSpec/MultipleMemoizedHelpers — fixture body, ids, and stub seams need their own let scaffolds.
# RSpec/SpecFilePathFormat — file is grouped under spec/integration/ alongside other live-API
# smokes (e.g. mcp_proxy_smoke_spec.rb); the cop's class-mirrored path heuristic would force
# spec/jobs/ which obscures the gating-by-env nature of these specs.
RSpec.describe SourceDocumentExtractionJob, :integration, type: :job do
  include ActiveJob::TestHelper

  before do
    skip "set BIRD_INTEGRATION=1 to run live Anthropic smoke" unless ENV["BIRD_INTEGRATION"] == "1"
    skip "ANTHROPIC_API_KEY not set" if ENV["ANTHROPIC_API_KEY"].to_s.empty?

    # WebMock would block api.anthropic.com — open net only after skip guards so
    # that any before-hooks added in the future don't run with WebMock disabled.
    WebMock.allow_net_connect!

    allow(BrainClient).to receive(:new).and_return(brain_client)
    allow(brain_client).to receive(:create_note) do |_pid, **kwargs|
      created_notes << kwargs
      { "id" => SecureRandom.uuid }
    end
    allow(ActionCable.server).to receive(:broadcast)
  end

  after do
    WebMock.disable_net_connect!(allow_localhost: false)
  end

  # Short, deliberately memo-shaped fixture. Memo classification → 1 note typical;
  # asserting note_count >= 1 keeps the spec robust to model drift while still
  # proving the Claude path executed end-to-end.
  let(:fixture_body) do
    <<~MD
      # Wikilink Resolution

      A [[wikilink]] in a note body is a string of the form `[[Title]]` that resolves
      at save time to another note within the same project. Resolution is title-or-alias
      based: if `Title` matches another note's title or any of its aliases, an edge
      of type `ce:references` is materialized. If no match exists, the wikilink stays
      as plain text and is re-checked on subsequent saves of either note. Renaming
      a note rewrites no other note's body — the link continues to resolve through
      the alias trail.
    MD
  end

  let(:project_id)      { SecureRandom.uuid }
  let(:upload_batch_id) { SecureRandom.uuid }

  let(:source_document) do
    create(
      :source_document,
      project_id:      project_id,
      upload_batch_id: upload_batch_id,
      filename:        "wikilink-resolution.md",
      relative_path:   "fixtures/wikilink-resolution.md",
      mime_type:       "text/markdown",
      byte_size:       fixture_body.bytesize,
      status:          "pending"
    ).tap do |doc|
      doc.file.attach(
        io:           StringIO.new(fixture_body),
        filename:     doc.filename,
        content_type: doc.mime_type
      )
    end
  end

  let(:brain_client)   { instance_double(BrainClient) }
  let(:created_notes)  { [] }

  it "round-trips a real fixture through Anthropic and emits valid notes" do
    described_class.perform_now(source_document.id)

    extraction = SourceExtraction.where(source_document_id: source_document.id).order(:created_at).last

    expect(extraction.status).to eq("completed"), "extraction failed: #{extraction.error_payload.inspect}"
    expect(extraction.note_count).to be >= 1
    expect(created_notes.size).to eq(extraction.note_count)

    created_notes.each do |kw|
      expect(kw[:author_type]).to eq("ce:AgentAuthor")
      expect(kw[:author_id]).to eq("finch-extractor:claude-haiku-4-5:1.0.0")
      expect(kw[:title]).to be_a(String).and(be_present)
      expect(kw[:body]).to be_a(String).and(be_present)
      expect(kw[:type]).to satisfy("be ce:Note or ce:ConceptNote") { |t| %w[ce:Note ce:ConceptNote].include?(t) }

      fm = kw[:frontmatter]
      expect(fm["sourcedFrom"] || fm[:sourcedFrom]).to eq(source_document.id)
      expect(fm["extractorRun"] || fm[:extractorRun]).to eq(extraction.id)
      expect(fm["extractorVersion"] || fm[:extractorVersion])
        .to eq("finch-extractor:claude-haiku-4-5:1.0.0")
    end

    # Visibility for human eyeball when the spec runs:
    warn "[uhvo smoke] #{extraction.note_count} notes:"
    created_notes.each { |kw| warn "  - #{kw[:type]}: #{kw[:title]}" }
  end
end
# rubocop:enable RSpec/MultipleMemoizedHelpers, RSpec/SpecFilePathFormat
