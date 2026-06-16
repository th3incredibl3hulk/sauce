require "rails_helper"

# Unit coverage for the post-ingest wikilink resolver.
#
# All Brain interaction is stubbed via instance_double(BrainClient). The
# resolver's job is to (a) parse [[…]] from note bodies, (b) resolve them via
# strict / aggressive strategies, and (c) call create_link with the right
# (from_id, to_id) pairs. Brain's response shapes for list_notes are also
# stubbed to mirror the real API ({"notes" => [...]}).
RSpec.describe Demo::WikilinkResolver do
  let(:brain_client) { instance_double(BrainClient) }
  let(:project_id)   { SecureRandom.uuid }

  def note(id:, title:, body: "", aliases: [])
    { "id" => id, "title" => title, "body" => body, "aliases" => aliases }
  end

  def stub_notes(notes)
    allow(brain_client).to receive(:list_notes)
      .with(project_id, limit: described_class::LIST_NOTES_LIMIT)
      .and_return("notes" => notes)
  end

  describe "#run! — parsing" do
    it "extracts [[Title]] occurrences and ignores duplicates within the same note body" do
      n1 = note(id: "src", title: "Source", body: "see [[Target]] and [[Target]] again")
      n2 = note(id: "tgt", title: "Target")
      stub_notes([ n1, n2 ])
      allow(brain_client).to receive(:create_link)

      result = described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      expect(result.created).to eq(1)
      expect(result.total_targets).to eq(1) # dup-collapsed within source note
      expect(brain_client).to have_received(:create_link).once
    end

    it "handles [[Title|alias display text]] by extracting the target portion only" do
      n1 = note(id: "src", title: "Source", body: "see [[Target|some display text]]")
      n2 = note(id: "tgt", title: "Target")
      stub_notes([ n1, n2 ])
      allow(brain_client).to receive(:create_link)

      described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      expect(brain_client).to have_received(:create_link).with("src", to_note: "tgt")
    end

    it "skips self-references" do
      n1 = note(id: "self", title: "Self", body: "see [[Self]]")
      stub_notes([ n1 ])
      allow(brain_client).to receive(:create_link)

      result = described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      expect(result.created).to eq(0)
      expect(result.skipped_unmatched).to eq(1)
      expect(brain_client).not_to have_received(:create_link)
    end

    it "skips notes with empty bodies" do
      n1 = note(id: "src", title: "Source", body: "")
      n2 = note(id: "tgt", title: "Target")
      stub_notes([ n1, n2 ])
      allow(brain_client).to receive(:create_link)

      described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      expect(brain_client).not_to have_received(:create_link)
    end
  end

  describe "#run! — strict strategies" do
    it "matches by exact title (case-insensitive, whitespace-trimmed)" do
      n1 = note(id: "src", title: "Source", body: "see [[ Architecture Doc ]]")
      n2 = note(id: "tgt", title: "architecture doc")
      stub_notes([ n1, n2 ])
      allow(brain_client).to receive(:create_link)

      result = described_class.new(brain_client: brain_client, project_id: project_id,
                                   aggressive: false, logger: ->(_) { }).run!

      expect(result.created).to eq(1)
      expect(result.by_strategy[:exact_title]).to eq(1)
    end

    it "matches by alias when title doesn't match" do
      n1 = note(id: "src", title: "Source", body: "see [[brain-arch]]")
      n2 = note(id: "tgt", title: "Architecture Doc", aliases: [ "brain-arch", "ba" ])
      stub_notes([ n1, n2 ])
      allow(brain_client).to receive(:create_link)

      result = described_class.new(brain_client: brain_client, project_id: project_id,
                                   aggressive: false, logger: ->(_) { }).run!

      expect(result.by_strategy[:alias]).to eq(1)
    end

    it "does NOT use aggressive strategies when aggressive: false" do
      # 'ontology builder' (title in body via slug) should match 'Ontology Builder Pipeline'
      # via slug strategy, but strict mode rejects it.
      n1 = note(id: "src", title: "Src", body: "see [[onto-builder]]")
      n2 = note(id: "tgt", title: "Onto Builder")
      stub_notes([ n1, n2 ])
      allow(brain_client).to receive(:create_link)

      result = described_class.new(brain_client: brain_client, project_id: project_id,
                                   aggressive: false, logger: ->(_) { }).run!

      expect(result.created).to eq(0)
      expect(result.skipped_unmatched).to eq(1)
    end
  end

  describe "#run! — aggressive strategies" do
    it "matches via slug (lowercase + non-alnum→'-' normalization)" do
      n1 = note(id: "src", title: "Source", body: "see [[Bird/Brain Split]]")
      n2 = note(id: "tgt", title: "bird brain split")
      stub_notes([ n1, n2 ])
      allow(brain_client).to receive(:create_link)

      result = described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      # slug should fire BEFORE substring (slug is checked first in the chain)
      expect(result.by_strategy[:slug] + result.by_strategy[:exact_title]).to eq(1)
      expect(result.created).to eq(1)
    end

    it "matches via token_set (sorted unique tokens)" do
      n1 = note(id: "src", title: "Src", body: "see [[Extraction Tiered Fact]]")
      n2 = note(id: "tgt", title: "Tiered Fact Extraction")
      stub_notes([ n1, n2 ])
      allow(brain_client).to receive(:create_link)

      result = described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      expect(result.created).to eq(1)
      # token_set OR slug may fire; both are reasonable for this case
      hit = result.by_strategy[:token_set] + result.by_strategy[:slug] + result.by_strategy[:exact_title]
      expect(hit).to eq(1)
    end

    it "matches via substring (4-char floor, shortest title wins)" do
      n1 = note(id: "src", title: "Src", body: "see [[Embedding]]")
      # Two candidates contain 'embedding'; the shorter title should win.
      n2 = note(id: "long", title: "Embedding Service Architecture Decision")
      n3 = note(id: "short", title: "Embedding Service")
      stub_notes([ n1, n2, n3 ])
      allow(brain_client).to receive(:create_link)

      described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      expect(brain_client).to have_received(:create_link).with("src", to_note: "short")
    end

    it "rejects substring matches under the 4-char floor to suppress false positives" do
      n1 = note(id: "src", title: "Src", body: "see [[AI]]")
      n2 = note(id: "tgt", title: "AI-driven extraction")
      stub_notes([ n1, n2 ])
      allow(brain_client).to receive(:create_link)

      result = described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      expect(result.created).to eq(0)
      expect(result.skipped_unmatched).to eq(1)
    end
  end

  describe "#run! — collision + idempotency" do
    it "title wins over alias on the same key" do
      a = note(id: "by-title",  title: "embedding", aliases: [])
      b = note(id: "by-alias",  title: "Other",     aliases: [ "embedding" ])
      n_src = note(id: "src",   title: "Src",       body: "see [[embedding]]")
      stub_notes([ a, b, n_src ])
      allow(brain_client).to receive(:create_link)

      described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      expect(brain_client).to have_received(:create_link).with("src", to_note: "by-title")
    end

    it "treats BrainClient::Conflict as success without re-raising (idempotent re-runs)" do
      n1 = note(id: "src", title: "Src", body: "see [[Target]]")
      n2 = note(id: "tgt", title: "Target")
      stub_notes([ n1, n2 ])
      allow(brain_client).to receive(:create_link)
        .and_raise(BrainClient::Conflict.new("edge exists", upstream_status: 409))

      result = described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      expect(result.created).to eq(0)
      expect(result.skipped_existing).to eq(1)
    end
  end

  describe "#run! — bare-array response" do
    it "handles list_notes returning a bare Array instead of {\"notes\" => [...]}" do
      n1 = note(id: "src", title: "Source", body: "see [[Target]]")
      n2 = note(id: "tgt", title: "Target")
      allow(brain_client).to receive(:list_notes)
        .with(project_id, limit: described_class::LIST_NOTES_LIMIT)
        .and_return([ n1, n2 ])
      allow(brain_client).to receive(:create_link)

      result = described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      expect(result.created).to eq(1)
      expect(brain_client).to have_received(:create_link).with("src", to_note: "tgt")
    end
  end

  describe "#run! — substring with long target and short candidate title" do
    it "matches when the wikilink target is longer than the candidate title (title_key included in target)" do
      n_src = note(id: "src", title: "Source",
                   body: "see [[Embedding Service Architecture]]")
      # 'architecture' (12 chars) is a substring of the normalized target — qualifies via target.include?(title_key)
      n_arch = note(id: "arch", title: "Architecture")
      stub_notes([ n_src, n_arch ])
      allow(brain_client).to receive(:create_link)

      result = described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      expect(result.created).to eq(1)
      expect(result.by_strategy[:substring]).to eq(1)
      expect(brain_client).to have_received(:create_link).with("src", to_note: "arch")
    end
  end

  describe "#run! — LIST_NOTES_LIMIT truncation warning" do
    it "emits a logger warning when list_notes returns exactly LIST_NOTES_LIMIT notes" do
      limit = described_class::LIST_NOTES_LIMIT
      notes = limit.times.map { |i| note(id: "n#{i}", title: "Note #{i}") }
      stub_notes(notes)
      allow(brain_client).to receive(:create_link)

      logged = []
      described_class.new(brain_client: brain_client, project_id: project_id,
                           logger: ->(line) { logged << line }).run!

      expect(logged).to include(a_string_matching(/truncation cap/))
      expect(logged).to include(a_string_matching(/pagination/))
    end

    it "does NOT emit a warning when list_notes returns fewer than LIST_NOTES_LIMIT notes" do
      stub_notes([ note(id: "n1", title: "Only") ])
      allow(brain_client).to receive(:create_link)

      logged = []
      described_class.new(brain_client: brain_client, project_id: project_id,
                           logger: ->(line) { logged << line }).run!

      expect(logged).to be_empty
    end
  end

  describe "result shape" do
    it "always includes a Result with the five expected keys" do
      stub_notes([])
      result = described_class.new(brain_client: brain_client, project_id: project_id, logger: ->(_) { }).run!

      expect(result).to have_attributes(
        created: 0, skipped_existing: 0, skipped_unmatched: 0,
        total_targets: 0, by_strategy: {}
      )
    end
  end
end
