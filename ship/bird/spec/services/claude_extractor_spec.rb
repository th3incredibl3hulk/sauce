# frozen_string_literal: true

# ClaudeExtractor — per-doc note extraction service spec.
#
# Pins the public surface, request shape, tool schema, response parsing,
# and error paths of ClaudeExtractor. The Anthropic SDK is stubbed at the
# `client.messages.create(...)` seam via the `client:` initializer kwarg.
#
# These tests do NOT hit the live API. Live-call coverage is T4.
require "rails_helper"

RSpec.describe ClaudeExtractor, type: :unit do
  # ---------------------------------------------------------------------------
  # Test doubles for the Anthropic SDK response surface.
  # ---------------------------------------------------------------------------
  let(:tool_input) do
    {
      document_classification: "decision_record",
      classification_reasoning: "ADR-shaped: a single decision and its alternatives.",
      notes: [
        {
          title: "Use Haiku For Per-Doc Extraction",
          body: "We pick Haiku 4.5 because it is fast and cheap enough for per-doc fan-out.",
          type: "ce:Note",
          aliases: [ "Haiku Per-Doc" ],
          frontmatter: { "decision" => "accepted" }
        },
        {
          title: "Alternative: Sonnet Batch Extraction",
          body: "Sonnet considered and rejected on cost grounds.",
          type: "ce:Note",
          aliases: [],
          frontmatter: {}
        }
      ]
    }
  end
  let(:body)          { "# Some Source\n\nA decision was made.\n" }
  let(:relative_path) { "docs/adr/001-thing.md" }

  let(:tool_use_block) do
    instance_double(
      Anthropic::Models::ToolUseBlock,
      type: :tool_use,
      name: "extract_notes",
      input: tool_input
    )
  end

  let(:usage) { instance_double(Anthropic::Models::Usage, output_tokens: 1234) }

  let(:response) do
    instance_double(
      Anthropic::Models::Message,
      content: [ tool_use_block ],
      stop_reason: :end_turn,
      usage: usage
    )
  end

  let(:messages_resource) { instance_double(Anthropic::Resources::Messages) }
  let(:client) { instance_double(Anthropic::Client, messages: messages_resource) }

  before do
    allow(messages_resource).to receive(:create).and_return(response)
  end


  # ---------------------------------------------------------------------------
  # 1–2: public surface
  # ---------------------------------------------------------------------------
  describe "public surface" do
    it ".call returns an array of normalized note hashes" do
      result = described_class.new(client: client).call(body: body, relative_path: relative_path)
      expect(result).to be_an(Array)
      expect(result.size).to eq(2)
      result.each do |note|
        expect(note.keys).to match_array(%i[title body type aliases frontmatter])
      end
    end

    it "#call_with_metadata returns hash with :classification, :classification_reasoning, :notes" do
      result = described_class.new(client: client).call_with_metadata(body: body, relative_path: relative_path)
      expect(result).to be_a(Hash)
      expect(result.keys).to match_array(%i[classification classification_reasoning notes])
      expect(result[:classification]).to eq("decision_record")
      expect(result[:classification_reasoning]).to eq("ADR-shaped: a single decision and its alternatives.")
      expect(result[:notes]).to be_an(Array)
      expect(result[:notes].size).to eq(2)
    end

    it ".call delegates to a fresh instance" do
      # Ensure the class-level convenience exists and works end-to-end.
      # Class method instantiates its own client (no DI), so we stub the SDK constructor.
      allow(Anthropic::Client).to receive(:new).and_return(client)
      result = described_class.call(body: body, relative_path: relative_path)
      expect(result).to be_an(Array)
      expect(result.size).to eq(2)
    end
  end

  # ---------------------------------------------------------------------------
  # 3–8: request shape
  # ---------------------------------------------------------------------------
  describe "request shape passed to client.messages.create" do
    let(:captured) { {} }

    before do
      allow(messages_resource).to receive(:create) do |**kwargs|
        captured.merge!(kwargs)
        response
      end
      described_class.new(client: client).call(body: body, relative_path: relative_path)
    end

    it "passes model: 'claude-haiku-4-5'" do
      expect(captured[:model]).to eq("claude-haiku-4-5")
    end

    it "passes max_tokens: 16_384" do
      expect(captured[:max_tokens]).to eq(16_384)
    end

    it "passes the frozen SYSTEM_PROMPT exactly (locks the prompt)" do
      expect(captured[:system]).to eq(ClaudeExtractor::SYSTEM_PROMPT)
      expect(ClaudeExtractor::SYSTEM_PROMPT).to be_frozen
    end

    it "passes tools: [TOOL_SCHEMA]" do
      expect(captured[:tools]).to eq([ ClaudeExtractor::TOOL_SCHEMA ])
    end

    it "passes tool_choice forcing the extract_notes tool" do
      expect(captured[:tool_choice]).to eq({ type: "tool", name: "extract_notes" })
    end

    it "passes a user message containing the relative_path and the document body" do
      expect(captured[:messages]).to be_an(Array)
      expect(captured[:messages].size).to eq(1)
      msg = captured[:messages].first
      expect(msg[:role]).to eq("user")
      expect(msg[:content]).to include(relative_path)
      expect(msg[:content]).to include(body)
    end
  end

  # ---------------------------------------------------------------------------
  # 9–12: tool schema shape
  # ---------------------------------------------------------------------------
  describe "TOOL_SCHEMA constant" do
    let(:schema) { ClaudeExtractor::TOOL_SCHEMA }

    it "names the tool 'extract_notes'" do
      expect(schema[:name]).to eq("extract_notes")
    end

    it "requires document_classification, classification_reasoning, and notes at the top level" do
      required = schema[:input_schema][:required]
      expect(required).to include("document_classification", "classification_reasoning", "notes")
    end

    it "constrains document_classification.enum to the five fixed shapes" do
      enum = schema[:input_schema][:properties][:document_classification][:enum]
      expect(enum).to eq(%w[decision_record glossary system_spec research memo])
    end

    it "requires title, body, type, aliases, frontmatter on each note item" do
      item_required = schema[:input_schema][:properties][:notes][:items][:required]
      expect(item_required).to eq(%w[title body type aliases frontmatter])
    end

    it "constrains note item type.enum to ce:Note and ce:ConceptNote" do
      type_enum = schema[:input_schema][:properties][:notes][:items][:properties][:type][:enum]
      expect(type_enum).to eq(%w[ce:Note ce:ConceptNote])
    end

    it "is frozen" do
      expect(schema).to be_frozen
    end
  end

  # ---------------------------------------------------------------------------
  # 13–16: response parsing
  # ---------------------------------------------------------------------------
  describe "response parsing" do
    it "happy path: returns the normalized notes from the tool_use block" do
      result = described_class.new(client: client).call(body: body, relative_path: relative_path)
      expect(result.first).to eq(
        title: "Use Haiku For Per-Doc Extraction",
        body: "We pick Haiku 4.5 because it is fast and cheap enough for per-doc fan-out.",
        type: "ce:Note",
        aliases: [ "Haiku Per-Doc" ],
        frontmatter: { "decision" => "accepted" }
      )
    end

    it "symbolizes top-level note keys" do
      result = described_class.new(client: client).call(body: body, relative_path: relative_path)
      result.each { |note| expect(note.keys).to all(be_a(Symbol)) }
    end

    it "defaults missing aliases to []" do
      tool_input[:notes] = [
        { title: "T", body: "B", type: "ce:Note", frontmatter: {} } # aliases missing
      ]
      result = described_class.new(client: client).call(body: body, relative_path: relative_path)
      expect(result.first[:aliases]).to eq([])
    end

    it "defaults nil aliases to []" do
      tool_input[:notes] = [
        { title: "T", body: "B", type: "ce:Note", aliases: nil, frontmatter: {} }
      ]
      result = described_class.new(client: client).call(body: body, relative_path: relative_path)
      expect(result.first[:aliases]).to eq([])
    end

    it "defaults missing frontmatter to {}" do
      tool_input[:notes] = [
        { title: "T", body: "B", type: "ce:Note", aliases: [] } # frontmatter missing
      ]
      result = described_class.new(client: client).call(body: body, relative_path: relative_path)
      expect(result.first[:frontmatter]).to eq({})
    end

    it "defaults non-hash frontmatter to {}" do
      tool_input[:notes] = [
        { title: "T", body: "B", type: "ce:Note", aliases: [], frontmatter: "not a hash" }
      ]
      result = described_class.new(client: client).call(body: body, relative_path: relative_path)
      expect(result.first[:frontmatter]).to eq({})
    end

    it ".call returns just the notes array; #call_with_metadata returns the wrapping hash" do
      extractor = described_class.new(client: client)
      notes_only = extractor.call(body: body, relative_path: relative_path)
      with_meta = extractor.call_with_metadata(body: body, relative_path: relative_path)
      expect(notes_only).to eq(with_meta[:notes])
      expect(with_meta).to include(:classification, :classification_reasoning)
    end

    context "when the tool_use block.input has string keys" do
      let(:tool_input) do
        {
          "document_classification" => "glossary",
          "classification_reasoning" => "Each section defines a term.",
          "notes" => [
            {
              "title" => "Wikilink",
              "body" => "A `[[Target]]` reference to another note.",
              "type" => "ce:ConceptNote",
              "aliases" => [],
              "frontmatter" => {}
            }
          ]
        }
      end

      it "parses string-keyed input identically to symbol-keyed input" do
        result = described_class.new(client: client).call_with_metadata(body: body, relative_path: relative_path)
        expect(result[:classification]).to eq("glossary")
        expect(result[:classification_reasoning]).to eq("Each section defines a term.")
        expect(result[:notes].size).to eq(1)
        expect(result[:notes].first[:title]).to eq("Wikilink")
        expect(result[:notes].first[:type]).to eq("ce:ConceptNote")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # 17–19: error paths (existing — narrowed to typed errors)
  # ---------------------------------------------------------------------------
  describe "error paths" do
    context "when stop_reason is :max_tokens" do
      let(:response) do
        instance_double(
          Anthropic::Models::Message,
          content: [ tool_use_block ],
          stop_reason: :max_tokens,
          usage: usage
        )
      end

      # Narrowed from bare raise_error(/max_tokens/) to typed TruncatedError.
      it "raises ClaudeExtractor::TruncatedError mentioning the token cap" do
        expect {
          described_class.new(client: client).call(body: body, relative_path: relative_path)
        }.to raise_error(ClaudeExtractor::TruncatedError, /max_tokens/)
      end

      it "raises ClaudeExtractor::TruncatedError mentioning the configured MAX_TOKENS value" do
        expect {
          described_class.new(client: client).call(body: body, relative_path: relative_path)
        }.to raise_error(ClaudeExtractor::TruncatedError, /16384|16_384/)
      end
    end

    context "when there is no tool_use block in the response" do
      # Using a plain double here: the parser's `find` predicate checks
      # `b.type == :tool_use` and short-circuits before touching .name on
      # non-tool-use blocks. instance_double("...TextBlock") refuses
      # because TextBlock has no public #name method.
      let(:text_block) { double("TextBlock", type: :text) } # rubocop:disable RSpec/VerifiedDoubles -- Anthropic::Models::TextBlock has no public #name; verified-double would reject the type-only stub used to exercise the `b.type == :tool_use` short-circuit

      let(:response) do
        instance_double(
          Anthropic::Models::Message,
          content: [ text_block ],
          stop_reason: :end_turn,
          usage: usage
        )
      end

      # Narrowed from bare raise_error to typed MissingToolUseError.
      it "raises ClaudeExtractor::MissingToolUseError mentioning the stop_reason" do
        expect {
          described_class.new(client: client).call(body: body, relative_path: relative_path)
        }.to raise_error(ClaudeExtractor::MissingToolUseError, /stop_reason/)
      end

      it "raises ClaudeExtractor::MissingToolUseError including the actual stop_reason value" do
        expect {
          described_class.new(client: client).call(body: body, relative_path: relative_path)
        }.to raise_error(ClaudeExtractor::MissingToolUseError, /end_turn/)
      end
    end

    context "when the tool_use block exists but input[:notes] is missing" do
      let(:tool_input) do
        {
          document_classification: "memo",
          classification_reasoning: "Short status update."
          # notes: missing entirely
        }
      end

      it "returns an empty notes array (does not crash)" do
        result = described_class.new(client: client).call(body: body, relative_path: relative_path)
        expect(result).to eq([])
      end

      it "via call_with_metadata still returns the classification + reasoning" do
        result = described_class.new(client: client).call_with_metadata(body: body, relative_path: relative_path)
        expect(result[:classification]).to eq("memo")
        expect(result[:classification_reasoning]).to eq("Short status update.")
        expect(result[:notes]).to eq([])
      end
    end

    context "when the tool_use block exists but input[:notes] is nil" do
      let(:tool_input) do
        {
          document_classification: "memo",
          classification_reasoning: "Short status update.",
          notes: nil
        }
      end

      it "returns an empty notes array (does not crash)" do
        result = described_class.new(client: client).call(body: body, relative_path: relative_path)
        expect(result).to eq([])
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Typed error class hierarchy
  # ---------------------------------------------------------------------------
  describe "error class hierarchy" do
    it "exposes a base ClaudeExtractor::Error class" do
      expect(defined?(ClaudeExtractor::Error)).to be_truthy
      expect(ClaudeExtractor::Error).to be < StandardError
    end

    it "exposes ClaudeExtractor::TruncatedError as a subclass of Error" do
      expect(ClaudeExtractor::TruncatedError).to be < ClaudeExtractor::Error
    end

    it "exposes ClaudeExtractor::MissingToolUseError as a subclass of Error" do
      expect(ClaudeExtractor::MissingToolUseError).to be < ClaudeExtractor::Error
    end

    it "exposes ClaudeExtractor::ParseError as a subclass of Error" do
      expect(ClaudeExtractor::ParseError).to be < ClaudeExtractor::Error
    end
  end

  # ---------------------------------------------------------------------------
  # Array(Hash) corruption guard — notes returned as a single Hash
  # ---------------------------------------------------------------------------
  describe "notes returned as a Hash (LLM tool-use failure mode)" do
    # Claude occasionally returns a single Hash instead of a one-element Array.
    # Array(hash) coerces it to [[k1,v1],[k2,v2]], then normalize calls
    # .transform_keys on an Array -> NoMethodError. The fix must detect this
    # and raise ParseError with an actionable message.
    let(:hash_notes_input) do
      {
        document_classification: "memo",
        classification_reasoning: "Single note returned as Hash by Claude.",
        notes: { title: "X", body: "Y", type: "ce:Note", aliases: [], frontmatter: {} }
      }
    end

    let(:hash_notes_block) do
      instance_double(
        Anthropic::Models::ToolUseBlock,
        type: :tool_use,
        name: "extract_notes",
        input: hash_notes_input
      )
    end

    let(:response) do
      instance_double(
        Anthropic::Models::Message,
        content: [ hash_notes_block ],
        stop_reason: :end_turn,
        usage: usage
      )
    end

    it "raises ClaudeExtractor::ParseError instead of NoMethodError" do
      expect {
        described_class.new(client: client).call(body: body, relative_path: relative_path)
      }.to raise_error(ClaudeExtractor::ParseError, /notes.*array/i)
    end

    it "raises a ClaudeExtractor::ParseError rather than a NoMethodError" do
      # Proves the impl detects Hash-notes before calling .transform_keys on it.
      # If the guard is absent, Ruby raises NoMethodError; with the guard,
      # ParseError is raised instead.
      expect {
        described_class.new(client: client).call(body: body, relative_path: relative_path)
      }.to raise_error(ClaudeExtractor::ParseError)
    end
  end

  # ---------------------------------------------------------------------------
  # Multiple tool_use blocks — use first, ignore extras
  # ---------------------------------------------------------------------------
  describe "multiple tool_use blocks in response content" do
    let(:second_tool_input) do
      {
        document_classification: "memo",
        classification_reasoning: "Second block — should be ignored.",
        notes: [
          { title: "Second Block Note", body: "This note is from the second block.", type: "ce:Note", aliases: [], frontmatter: {} }
        ]
      }
    end

    let(:second_tool_use_block) do
      instance_double(
        Anthropic::Models::ToolUseBlock,
        type: :tool_use,
        name: "extract_notes",
        input: second_tool_input
      )
    end

    let(:response) do
      instance_double(
        Anthropic::Models::Message,
        content: [ tool_use_block, second_tool_use_block ],
        stop_reason: :end_turn,
        usage: usage
      )
    end

    it "uses the first extract_notes tool_use block" do
      result = described_class.new(client: client).call(body: body, relative_path: relative_path)
      titles = result.map { |n| n[:title] }
      expect(titles).to include("Use Haiku For Per-Doc Extraction")
    end

    it "ignores subsequent extract_notes blocks (result does not include second block's notes)" do
      result = described_class.new(client: client).call(body: body, relative_path: relative_path)
      titles = result.map { |n| n[:title] }
      expect(titles).not_to include("Second Block Note")
    end

    it "logs a warning via Rails.logger when multiple tool_use blocks are present" do
      allow(Rails.logger).to receive(:warn)
      described_class.new(client: client).call(body: body, relative_path: relative_path)
      expect(Rails.logger).to have_received(:warn).with(/multiple.*tool_use|tool_use.*multiple/i)
    end
  end

  # ---------------------------------------------------------------------------
  # Defensive parse on unexpected block.input shapes
  # ---------------------------------------------------------------------------
  describe "unexpected block.input shapes" do
    context "when block.input is nil" do
      let(:nil_input_block) do
        instance_double(
          Anthropic::Models::ToolUseBlock,
          type: :tool_use,
          name: "extract_notes",
          input: nil
        )
      end

      let(:response) do
        instance_double(
          Anthropic::Models::Message,
          content: [ nil_input_block ],
          stop_reason: :end_turn,
          usage: usage
        )
      end

      it "raises ClaudeExtractor::ParseError" do
        expect {
          described_class.new(client: client).call(body: body, relative_path: relative_path)
        }.to raise_error(ClaudeExtractor::ParseError)
      end
    end

    context "when block.input is a non-Hash scalar (e.g. a String)" do
      let(:scalar_input_block) do
        instance_double(
          Anthropic::Models::ToolUseBlock,
          type: :tool_use,
          name: "extract_notes",
          input: "unexpected string"
        )
      end

      let(:response) do
        instance_double(
          Anthropic::Models::Message,
          content: [ scalar_input_block ],
          stop_reason: :end_turn,
          usage: usage
        )
      end

      it "raises ClaudeExtractor::ParseError" do
        expect {
          described_class.new(client: client).call(body: body, relative_path: relative_path)
        }.to raise_error(ClaudeExtractor::ParseError)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Anthropic SDK exception passthrough
  # ---------------------------------------------------------------------------
  describe "Anthropic SDK exceptions propagate to the caller" do
    # The Anthropic SDK error constructors take keyword-only arguments.
    # We build minimal stubs for required kwargs and use `and_raise` so the
    # extractor's call path is exercised without invoking real network code.
    let(:fake_url) { "https://api.anthropic.com/v1/messages" }
    let(:fake_request) { nil }
    let(:fake_response) { nil }
    let(:fake_headers) { {} }

    context "when the SDK raises Anthropic::Errors::RateLimitError" do
      before do
        allow(messages_resource).to receive(:create).and_raise(
          Anthropic::Errors::RateLimitError.new(
            url: fake_url,
            status: 429,
            headers: fake_headers,
            body: { "error" => { "message" => "rate limit exceeded" } },
            request: fake_request,
            response: fake_response
          )
        )
      end

      it "lets the RateLimitError propagate (extractor does not swallow it)" do
        expect {
          described_class.new(client: client).call(body: body, relative_path: relative_path)
        }.to raise_error(Anthropic::Errors::RateLimitError)
      end
    end

    context "when the SDK raises Anthropic::Errors::APIConnectionError" do
      before do
        allow(messages_resource).to receive(:create).and_raise(
          Anthropic::Errors::APIConnectionError.new(
            url: fake_url
          )
        )
      end

      it "lets the APIConnectionError propagate" do
        expect {
          described_class.new(client: client).call(body: body, relative_path: relative_path)
        }.to raise_error(Anthropic::Errors::APIConnectionError)
      end
    end

    context "when the SDK raises Anthropic::Errors::AuthenticationError" do
      before do
        allow(messages_resource).to receive(:create).and_raise(
          Anthropic::Errors::AuthenticationError.new(
            url: fake_url,
            status: 401,
            headers: fake_headers,
            body: { "error" => { "message" => "invalid api key" } },
            request: fake_request,
            response: fake_response
          )
        )
      end

      it "lets the AuthenticationError propagate" do
        expect {
          described_class.new(client: client).call(body: body, relative_path: relative_path)
        }.to raise_error(Anthropic::Errors::AuthenticationError)
      end
    end
  end
end
