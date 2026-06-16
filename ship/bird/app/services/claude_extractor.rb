# frozen_string_literal: true

require "anthropic"

# ClaudeExtractor — per-doc note extraction service.
#
# Calls Claude Haiku with structured tool-use output to produce an array
# of normalized note hashes from a single source document body. The
# orchestrating ActiveJob (SourceDocumentExtractionJob) is responsible
# for persisting the result via BrainClient.
#
# Public surface:
#   ClaudeExtractor.call(body:, relative_path:) #=> [{title:, body:, type:, aliases:, frontmatter:}, ...]
#
# All keys symbolized. `aliases` defaults to []; `frontmatter` defaults to {}.
# Bird-reserved frontmatter keys (path/sourcedFrom/extractorRun/extractorVersion)
# are NOT scrubbed here — the prompt instructs Claude to omit them, and the
# orchestrator sets them post-hoc anyway. If Claude returns them, the
# orchestrator's merge order overrides them.
class ClaudeExtractor
  # Typed error hierarchy — callers may rescue specific subtypes.
  class Error < StandardError; end
  class TruncatedError < Error; end
  class MissingToolUseError < Error; end
  class ParseError < Error; end

  MODEL = "claude-haiku-4-5"
  # Haiku 4.5 supports up to 64K output. 16K leaves headroom for 5–15 notes
  # from a large research doc without truncating mid-tool-call.
  MAX_TOKENS = 16_384
  TOOL_NAME = "extract_notes"

  SYSTEM_PROMPT = <<~PROMPT.freeze
    You are a knowledge-graph note extractor. Given a single source document, emit
    an array of atomic notes by calling the `extract_notes` tool exactly once.

    A note is a self-contained, graph-stable idea: a concept, a decision, a claim,
    a finding. Notes become nodes in a knowledge graph; their bodies may reference
    each other via [[Wikilinks]].

    ── STEP 1: Classify the document ────────────────────────────────────────────
    Before extracting, pick the document's shape (`document_classification`):

      - "decision_record"  — ADR, RFC, decision memo. The point is ONE decision.
      - "glossary"         — sections each define a term ("X is...", "An X is a Y that...").
      - "system_spec"      — architecture doc, design doc, technical spec describing
                             a system's pieces and how they fit together.
      - "research"         — narrative exploration of a problem space, with findings
                             and arguments.
      - "memo"             — short note, status update, or summary.

    Then write `classification_reasoning` (1–2 sentences) explaining the choice.

    ── STEP 2: Extract notes per shape ──────────────────────────────────────────
    Target counts by shape (these are TARGETS — go LOWER if the doc is thin):

      - decision_record  →  1 note for the decision itself.
                            Optional: 1 note per ALTERNATIVE genuinely worth
                            preserving as graph knowledge. Total typically 1–3.
      - glossary         →  one ce:ConceptNote per defined term.
                            (8 terms = 8 notes. 30 terms = 30 notes.)
      - system_spec      →  one note per MAJOR architectural idea or component.
                            NOT one-per-heading. Sub-sections that elaborate the
                            same idea fold into the parent note. Total typically 5–15.
      - research         →  one note per distinct finding, claim, or argument.
                            Total typically 3–10.
      - memo             →  usually 1 note capturing the key claim. Rarely >3.

    When in doubt, prefer FEWER, BIGGER notes over MORE, SMALLER notes. A note
    that says "A and B and C are related because D" is better than four
    fragmented notes.

    ── STEP 3: Do NOT extract notes for ─────────────────────────────────────────
      - File-change lists, diff summaries, "files modified" sections.
      - TODO lists, open-questions lists, follow-up checklists.
      - PR / commit metadata, review checklists.
      - Step-by-step procedural instructions ("run X, then Y").
      - Section headings whose only purpose is to announce structure
        ("Approach", "Implementation", "Background") — fold the content into
        the relevant idea-note instead.
      - YAML frontmatter content (the system already lifts that separately).

    ── Note types ───────────────────────────────────────────────────────────────
      - "#{Ontology::CONCEPT_NOTE}" — the note DEFINES A THING. The body answers "what is X".
                           Examples: "Domain", "Wikilink", "Context Graph", "MCP Server".
                           A glossary doc should produce mostly #{Ontology::CONCEPT_NOTE}.
      - "#{Ontology::NOTE}"        — everything else: decisions, observations, claims,
                           explanations of how/why something works, findings.

    ── Title rules ──────────────────────────────────────────────────────────────
      - Descriptive Title Case, unique within the document (titles are wikilink targets).
      - Concise; no trailing punctuation.
      - Do NOT prefix with the document name or doc identifier ("ADR-003: ..." is wrong).

    ── Body rules ───────────────────────────────────────────────────────────────
      - Bodies are SUMMARIES. Aim for 2–6 sentences; never exceed ~150 words.
      - Markdown allowed. Cross-note references via [[Other Note Title]].
      - Self-contained: a reader looking at the body alone should understand the note.
      - Do NOT copy sections verbatim — distill the idea.

    ── Aliases ──────────────────────────────────────────────────────────────────
      - Alternative names for the note that should resolve as wikilink targets.
      - Empty array `[]` if none — do not invent.

    ── Frontmatter ──────────────────────────────────────────────────────────────
      - Optional structured metadata (key-value). Default `{}`.
      - Do NOT supply: path, sourcedFrom, extractorRun, extractorVersion. The system sets these.
  PROMPT

  TOOL_SCHEMA = {
    name: TOOL_NAME,
    description: "Emit the array of notes extracted from this source document, after first classifying the document.",
    input_schema: {
      type: "object",
      properties: {
        document_classification: {
          type: "string",
          enum: %w[decision_record glossary system_spec research memo],
          description: "Document shape. Drives note granularity and counts (see system prompt)."
        },
        classification_reasoning: {
          type: "string",
          description: "1–2 sentence justification for the chosen classification. Forces structural thinking before extraction."
        },
        notes: {
          type: "array",
          description: "Atomic notes derived from the source document, sized appropriately to document_classification.",
          items: {
            type: "object",
            properties: {
              title:       { type: "string", description: "Descriptive Title Case label, unique within this document." },
              body:        { type: "string", description: "Self-contained markdown body, 2–6 sentences. May contain [[Wikilinks]]." },
              type:        { type: "string", enum: [ Ontology::NOTE, Ontology::CONCEPT_NOTE ], description: "#{Ontology::CONCEPT_NOTE} when the note DEFINES a thing; otherwise #{Ontology::NOTE}." },
              aliases:     { type: "array", items: { type: "string" }, description: "Alternative names. Empty array if none — do not invent." },
              frontmatter: { type: "object", description: "Structured metadata. Omit Bird-reserved keys (path, sourcedFrom, extractorRun, extractorVersion)." }
            },
            required: %w[title body type aliases frontmatter]
          }
        }
      },
      required: %w[document_classification classification_reasoning notes]
    }
  }.freeze

  def self.call(body:, relative_path:)
    new.call(body: body, relative_path: relative_path)
  end

  def initialize(client: nil)
    @client = client || Anthropic::Client.new
  end

  def call(body:, relative_path:)
    call_with_metadata(body: body, relative_path: relative_path).fetch(:notes)
  end

  # Spike-only: returns classification metadata alongside notes so the rake
  # harness (lib/tasks/uhvo_spike.rake) can show what shape Claude inferred.
  # Production callers use #call; this method is not part of the locked
  # contract.
  def call_with_metadata(body:, relative_path:)
    response = @client.messages.create(
      model: MODEL,
      max_tokens: MAX_TOKENS,
      system: SYSTEM_PROMPT,
      tools: [ TOOL_SCHEMA ],
      tool_choice: { type: "tool", name: TOOL_NAME },
      messages: [
        {
          role: "user",
          content: <<~USER
            Source document path: #{relative_path}

            ---

            #{body}
          USER
        }
      ]
    )

    extract_full(response)
  end

  private

  def extract_full(response)
    if response.stop_reason == :max_tokens
      raise TruncatedError, "Claude truncated response at max_tokens=#{MAX_TOKENS} — output_tokens=#{response.usage.output_tokens}"
    end

    # If multiple matching blocks are present, warn and use the first — the
    # API contract calls the tool exactly once, so >1 is unexpected.
    matching = response.content.select { |b| b.type == :tool_use && b.name == TOOL_NAME }
    if matching.empty?
      raise MissingToolUseError, "no tool_use block in response (stop_reason=#{response.stop_reason})"
    end

    if matching.size > 1
      Rails.logger.warn("[ClaudeExtractor] multiple tool_use blocks found (#{matching.size}); using first")
    end

    block = matching.first
    input = block.input
    raise ParseError, "tool_use block has no input" if input.nil?
    raise ParseError, "tool_use block input is not a Hash; got #{input.class}" unless input.is_a?(Hash)

    notes_input = sym_or_str(input, :notes)
    notes_input = [] if notes_input.nil?
    unless notes_input.is_a?(Array)
      raise ParseError, "expected `notes` to be an Array; got #{notes_input.class}"
    end

    notes = notes_input.map { |n| normalize(n) }

    {
      classification:           sym_or_str(input, :document_classification),
      classification_reasoning: sym_or_str(input, :classification_reasoning),
      notes:                    notes
    }
  end

  def sym_or_str(hash, key)
    hash[key] || hash[key.to_s]
  end

  def normalize(note)
    h = note.transform_keys(&:to_sym)
    {
      title:       h[:title].to_s,
      body:        h[:body].to_s,
      type:        h[:type].to_s,
      aliases:     Array(h[:aliases]),
      frontmatter: h[:frontmatter].is_a?(Hash) ? h[:frontmatter] : {}
    }
  end
end
