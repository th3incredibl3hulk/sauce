# frozen_string_literal: true

module Demo
  # Demo-only wikilink resolver.
  #
  # This service does a single post-ingest pass: scan every note body
  # for [[Title]] occurrences, look up matching notes, and POST an edge via
  # BrainClient#create_link.
  #
  # Resolution strategies, in decreasing precision (first match wins):
  #
  #   exact_title — strict normalization (lower + strip), title or alias hit
  #   alias       — same normalization, alias-only hit
  #   slug        — lowercased, non-alphanumeric → '-' (e.g. "Bird/Brain Split"
  #                 ↔ "bird-brain-split"). Catches punctuation/casing drift.
  #   token_set   — sorted unique alphanumeric tokens (e.g. "Tiered Fact
  #                 Extraction" ↔ "Extraction, Tiered Fact"). Catches reordering.
  #   substring   — wikilink contained in note title (or vice-versa) with a
  #                 4-char floor to suppress garbage matches. Pick the most
  #                 specific (shortest title) match to avoid edge inflation.
  #
  # Strict mode disables the bottom three; aggressive mode (default) enables
  # all five and reports per-strategy counts so the operator can see which
  # families of links got resolved.
  #
  # Limitations of this demo-only implementation:
  #   - One-shot at bootstrap time. Notes added later won't get incoming edges.
  #   - No rename-tracking, no alias-trail walking, no edge teardown.
  #
  # Output edges have rel_type "ce:references" (Brain default).
  class WikilinkResolver
    # `[[Target]]` or `[[Target|alias]]`. Capture the target portion only.
    WIKILINK_RE = /\[\[([^\]\|]+?)(?:\|[^\]]+)?\]\]/

    LIST_NOTES_LIMIT     = 1000
    SUBSTRING_MIN_LENGTH = 4

    Result = Struct.new(:created, :skipped_existing, :skipped_unmatched,
                        :total_targets, :by_strategy, keyword_init: true)

    def initialize(brain_client:, project_id:, aggressive: true, logger: ->(line) { puts line })
      @client = brain_client
      @project_id = project_id
      @aggressive = aggressive
      @logger = logger
    end

    def run!
      response = @client.list_notes(@project_id, limit: LIST_NOTES_LIMIT)
      notes = response.is_a?(Hash) ? response.fetch("notes", []) : Array(response)

      if notes.size >= LIST_NOTES_LIMIT
        @logger.call(
          "WikilinkResolver: list_notes returned at the truncation cap " \
          "(#{notes.size} of LIST_NOTES_LIMIT=#{LIST_NOTES_LIMIT}); " \
          "edges may be incomplete. Proper pagination needed."
        )
      end

      idx = build_indexes(notes)

      created = 0
      skipped_existing = 0
      skipped_unmatched = 0
      total_targets = 0
      by_strategy = Hash.new(0)

      notes.each do |note|
        body = note["body"].to_s
        next if body.empty?

        body.scan(WIKILINK_RE).map(&:first).uniq.each do |raw_target|
          total_targets += 1
          strategy, to_id = resolve(raw_target, note["id"], idx)
          if to_id.nil?
            skipped_unmatched += 1
            next
          end
          begin
            @client.create_link(note["id"], to_note: to_id)
            created += 1
            by_strategy[strategy] += 1
          rescue BrainClient::Conflict
            skipped_existing += 1
          end
        end
      end

      Result.new(created: created, skipped_existing: skipped_existing,
                 skipped_unmatched: skipped_unmatched, total_targets: total_targets,
                 by_strategy: by_strategy)
    end

    private

    def resolve(raw_target, source_id, idx)
      strict_key = normalize_strict(raw_target)
      if (to_id = idx[:title][strict_key]) && to_id != source_id
        return [ :exact_title, to_id ]
      end
      if (to_id = idx[:alias][strict_key]) && to_id != source_id
        return [ :alias, to_id ]
      end
      return [ nil, nil ] unless @aggressive

      slug_key = slugify(raw_target)
      if (to_id = idx[:slug][slug_key]) && to_id != source_id
        return [ :slug, to_id ]
      end

      token_key = tokenize(raw_target)
      if (to_id = idx[:token_set][token_key]) && to_id != source_id
        return [ :token_set, to_id ]
      end

      if (to_id = substring_match(raw_target, idx, source_id))
        return [ :substring, to_id ]
      end

      [ nil, nil ]
    end

    # Returns the most specific (shortest title) substring hit. Skips matches
    # where the shorter side falls below SUBSTRING_MIN_LENGTH to avoid 1–3-char
    # tokens like "AI" / "MCP" colliding with every paragraph.
    def substring_match(raw_target, idx, source_id)
      target = normalize_strict(raw_target)
      return nil if target.length < SUBSTRING_MIN_LENGTH

      best_id = nil
      best_len = Float::INFINITY
      idx[:title].each do |title_key, note_id|
        next if note_id == source_id
        next if title_key.length < SUBSTRING_MIN_LENGTH

        if title_key.include?(target) || target.include?(title_key)
          if title_key.length < best_len
            best_id = note_id
            best_len = title_key.length
          end
        end
      end
      best_id
    end

    def build_indexes(notes)
      title = {}
      alias_idx = {}
      slug = {}
      token_set = {}

      notes.each do |note|
        id = note["id"]
        t = note["title"].to_s
        next if t.empty?

        # Title wins on collision; later notes don't overwrite earlier titles.
        title[normalize_strict(t)] ||= id
        slug[slugify(t)] ||= id
        token_set[tokenize(t)] ||= id

        Array(note["aliases"]).each do |a|
          a_str = a.to_s
          next if a_str.empty?
          alias_idx[normalize_strict(a_str)] ||= id
          slug[slugify(a_str)] ||= id
          token_set[tokenize(a_str)] ||= id
        end
      end

      { title: title, alias: alias_idx, slug: slug, token_set: token_set }
    end

    def normalize_strict(s)
      s.to_s.strip.downcase
    end

    def slugify(s)
      s.to_s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-|-\z/, "")
    end

    def tokenize(s)
      s.to_s.downcase.scan(/[a-z0-9]+/).uniq.sort.join("-")
    end
  end
end
