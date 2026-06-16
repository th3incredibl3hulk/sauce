# frozen_string_literal: true

require "rails_helper"

# Tenant scoping deferred to follow-up bead per i2y demo anonymous-principal posture.
RSpec.describe SourceDocument, type: :model do
  let(:project_id)      { SecureRandom.uuid }
  let(:upload_batch_id) { SecureRandom.uuid }
  # tenant_id is now required. Seed a test tenant here so all existing specs
  # that use valid_attrs remain green after the presence constraint is added.
  let(:test_tenant)     { Tenant.create!(id: SecureRandom.uuid, slug: "t-#{SecureRandom.hex(4)}", name: "Spec Tenant") }
  let(:valid_attrs) do
    {
      project_id:     project_id,
      filename:       "readme.md",
      relative_path:  "readme.md",
      mime_type:      "text/markdown",
      byte_size:      100,
      content_hash:   "a" * 64,
      upload_batch_id: upload_batch_id,
      status:         "pending",
      tenant_id:      test_tenant.id
    }
  end

  describe "ActiveRecord identity" do
    it "is defined as a constant" do
      expect(Object.const_defined?(:SourceDocument)).to be(true),
        "SourceDocument model is not defined"
    end

    it "is an ApplicationRecord subclass" do
      expect(described_class.ancestors).to include(ApplicationRecord)
    end

    it "uses a UUID primary key" do
      expect(described_class.column_for_attribute(:id).sql_type_metadata.sql_type).to match(/uuid/i)
    end

    it "has a UUID project_id column" do
      expect(described_class.column_for_attribute(:project_id).sql_type_metadata.sql_type).to match(/uuid/i)
    end

    it "has a jsonb yaml_frontmatter column" do
      expect(described_class.column_for_attribute(:yaml_frontmatter).sql_type_metadata.sql_type).to match(/jsonb/i)
    end

    it "has a UUID upload_batch_id column" do
      expect(described_class.column_for_attribute(:upload_batch_id).sql_type_metadata.sql_type).to match(/uuid/i)
    end

    it "has a timestamptz deleted_at column" do
      expect(described_class.column_for_attribute(:deleted_at).sql_type_metadata.sql_type).to match(/timestamp/i)
    end

    it "indexes project_id" do
      indexes = ActiveRecord::Base.connection.indexes(described_class.table_name)
      expect(indexes.map(&:columns)).to include([ "project_id" ])
    end

    it "indexes upload_batch_id" do
      indexes = ActiveRecord::Base.connection.indexes(described_class.table_name)
      expect(indexes.map(&:columns)).to include([ "upload_batch_id" ])
    end

    it "indexes content_hash via the composite (tenant_id, project_id, content_hash) partial index" do
      # The standalone single-column content_hash index was superseded by
      # a composite unique partial index in 20260427000004 — pure
      # single-hash lookups don't appear in this app's query catalog. The
      # composite was later widened to include tenant_id (20260502000002,
      # F28) so cross-tenant content_hash collisions don't fire
      # RecordNotUnique on the second tenant's insert.
      indexes = ActiveRecord::Base.connection.indexes(described_class.table_name)
      expect(indexes.map(&:columns)).to include([ "tenant_id", "project_id", "content_hash" ])
    end
  end

  describe "validations" do
    subject(:source_document) { described_class.new(valid_attrs) }

    context "with valid attributes" do
      it "is valid" do
        expect(source_document).to be_valid
      end
    end

    context "with the project_id attribute" do
      it "is required (validates presence)" do
        source_document.project_id = nil
        expect(source_document).not_to be_valid
        expect(source_document.errors[:project_id]).not_to be_empty
      end
    end

    context "with the filename attribute" do
      it "is required (validates presence)" do
        source_document.filename = nil
        expect(source_document).not_to be_valid
        expect(source_document.errors[:filename]).not_to be_empty
      end

      it "rejects empty string" do
        source_document.filename = ""
        expect(source_document).not_to be_valid
        expect(source_document.errors[:filename]).not_to be_empty
      end
    end

    context "with the relative_path attribute" do
      it "is required (validates presence)" do
        source_document.relative_path = nil
        expect(source_document).not_to be_valid
        expect(source_document.errors[:relative_path]).not_to be_empty
      end
    end

    context "with the mime_type attribute" do
      it "is required (validates presence)" do
        source_document.mime_type = nil
        expect(source_document).not_to be_valid
        expect(source_document.errors[:mime_type]).not_to be_empty
      end
    end

    context "with the mime_type attribute (RFC type/subtype hardening, T1)" do
      # Pin: mime_type must match \A[\w.-]+/[\w.+-]+\z so callers cannot
      # smuggle parameters, header newlines, or stray whitespace into a
      # column that the controller layer surfaces back to clients.
      it "accepts a basic text/markdown" do
        source_document.mime_type = "text/markdown"
        expect(source_document).to be_valid
      end

      it "accepts application/json" do
        source_document.mime_type = "application/json"
        expect(source_document).to be_valid
      end

      it "accepts a structured-syntax suffix subtype (application/vnd.api+json)" do
        source_document.mime_type = "application/vnd.api+json"
        expect(source_document).to be_valid
      end

      it "rejects a value containing a space" do
        source_document.mime_type = "foo bar"
        expect(source_document).not_to be_valid
        expect(source_document.errors[:mime_type]).not_to be_empty
      end

      it "rejects a value with no slash separator" do
        source_document.mime_type = "foo"
        expect(source_document).not_to be_valid
        expect(source_document.errors[:mime_type]).not_to be_empty
      end

      it "rejects a value with a header-injection newline" do
        source_document.mime_type = "text/plain\nX-Injected: yes"
        expect(source_document).not_to be_valid
        expect(source_document.errors[:mime_type]).not_to be_empty
      end

      it "rejects a value carrying parameters (charset=...)" do
        # Controllers must normalize "text/plain; charset=utf-8" down to
        # "text/plain" before persisting; the model itself does not accept
        # parameters in this column.
        source_document.mime_type = "text/plain; charset=utf-8"
        expect(source_document).not_to be_valid
        expect(source_document.errors[:mime_type]).not_to be_empty
      end

      it "rejects an empty-string mime_type via the format check (separate from presence)" do
        # Presence validation already rejects "", but pin the format-validator
        # branch independently so a future GREEN that drops `presence: true`
        # still keeps the format guard.
        source_document.mime_type = ""
        expect(source_document).not_to be_valid
        expect(source_document.errors[:mime_type]).not_to be_empty
      end

      it "attaches the format error to :mime_type with a 'type/subtype' shaped message" do
        # Mutation guard: a future GREEN could keep the validator firing but
        # change the message text or attach the error to :base. Pin both —
        # the error key and the message substring — so callers (controllers,
        # error renderers) get a stable, attribute-scoped message.
        source_document.mime_type = "no-slash-here"
        expect(source_document).not_to be_valid
        expect(source_document.errors[:mime_type]).to include(a_string_matching(/type\/subtype/))
      end
    end

    context "with the filename attribute (NUL-byte hardening, T1)" do
      # Pin: filename must reject any string containing \x00. Closes the
      # extension-allowlist bypass where File.extname("shell.exe\x00.md")
      # returns ".md" but POSIX file writes truncate at NUL.
      it "rejects a filename containing an embedded NUL byte" do
        source_document.filename = "shell.exe\x00.md"
        expect(source_document).not_to be_valid
        expect(source_document.errors[:filename]).not_to be_empty
      end

      it "rejects a filename that ends in a NUL byte" do
        source_document.filename = "readme.md\x00"
        expect(source_document).not_to be_valid
        expect(source_document.errors[:filename]).not_to be_empty
      end

      it "rejects a filename that begins with a NUL byte" do
        source_document.filename = "\x00readme.md"
        expect(source_document).not_to be_valid
        expect(source_document.errors[:filename]).not_to be_empty
      end
    end

    context "with the byte_size attribute" do
      it "is required (validates presence)" do
        source_document.byte_size = nil
        expect(source_document).not_to be_valid
        expect(source_document.errors[:byte_size]).not_to be_empty
      end

      it "accepts byte_size of 0 (empty file is allowed at the validation layer)" do
        source_document.byte_size = 0
        expect(source_document).to be_valid
      end

      it "rejects negative byte_size" do
        source_document.byte_size = -1
        expect(source_document).not_to be_valid
        expect(source_document.errors[:byte_size]).not_to be_empty
      end
    end

    context "with the content_hash attribute" do
      it "is valid when nil (e.g. status: pending or skipped before sniff)" do
        source_document.content_hash = nil
        expect(source_document).to be_valid
      end

      it "is valid when 64 lowercase hex chars" do
        source_document.content_hash = "0" * 64
        expect(source_document).to be_valid
      end

      it "rejects content_hash shorter than 64 chars" do
        source_document.content_hash = "a" * 63
        expect(source_document).not_to be_valid
        expect(source_document.errors[:content_hash]).not_to be_empty
      end

      it "rejects content_hash longer than 64 chars" do
        source_document.content_hash = "a" * 65
        expect(source_document).not_to be_valid
        expect(source_document.errors[:content_hash]).not_to be_empty
      end

      it "rejects content_hash with uppercase hex chars" do
        source_document.content_hash = "A" * 64
        expect(source_document).not_to be_valid
        expect(source_document.errors[:content_hash]).not_to be_empty
      end

      it "rejects content_hash with non-hex chars" do
        source_document.content_hash = "g" * 64
        expect(source_document).not_to be_valid
        expect(source_document.errors[:content_hash]).not_to be_empty
      end
    end

    context "with the status attribute" do
      %w[pending extracting completed failed skipped].each do |allowed|
        it "accepts status: #{allowed.inspect}" do
          source_document.status = allowed
          expect(source_document).to be_valid
        end
      end

      it "rejects an unknown status value" do
        # Whether the rejection mechanism is an ArgumentError (enum) or
        # a validation failure (inclusion validator) is GREEN's choice.
        rejected =
          begin
            source_document.status = "weird-state"
            !source_document.valid?
          rescue ArgumentError
            true
          end
        expect(rejected).to be(true)
      end

      it "defaults to 'pending' on a freshly-built record when status is unset" do
        attrs = valid_attrs.dup
        attrs.delete(:status)
        record = described_class.new(attrs)
        expect(record.status).to eq("pending")
      end
    end
  end

  describe "ALLOWED_EXTENSIONS constant" do
    let(:expected_extensions) do
      %w[.md .markdown .mdown .mkd .txt .text .rst .org .adoc .asciidoc .tex
         .json .yaml .yml .toml .csv .tsv .log .html .htm .xml]
    end

    it "is defined on the class" do
      expect(described_class.const_defined?(:ALLOWED_EXTENSIONS)).to be(true)
    end

    it "contains exactly the expected set of extensions" do
      expect(described_class::ALLOWED_EXTENSIONS.to_a.map(&:to_s).sort)
        .to eq(expected_extensions.sort)
    end
  end

  describe ".extension_allowed?" do
    it "returns true for a basic .md file" do
      expect(described_class.extension_allowed?("foo.md")).to be(true)
    end

    it "is case-insensitive (uppercase ext)" do
      expect(described_class.extension_allowed?("foo.MD")).to be(true)
    end

    it "is case-insensitive (mixed case ext)" do
      expect(described_class.extension_allowed?("foo.Md")).to be(true)
    end

    it "returns false for a disallowed extension" do
      expect(described_class.extension_allowed?("foo.exe")).to be(false)
    end

    it "returns false for a file with no extension" do
      expect(described_class.extension_allowed?("foo")).to be(false)
    end

    it "evaluates only the final extension (foo.tar.gz is gz, not allowed)" do
      expect(described_class.extension_allowed?("foo.tar.gz")).to be(false)
    end

    it "returns true when only the final extension is allowed (e.g. notes.bak.md)" do
      expect(described_class.extension_allowed?("notes.bak.md")).to be(true)
    end

    it "handles full relative paths, not just basenames" do
      expect(described_class.extension_allowed?("docs/sub/readme.md")).to be(true)
    end

    it "returns false for empty string and nil (helper does .to_s coercion)" do
      # Boundary pin: nil and "" both coerce to empty extname -> false; the
      # method is null-safe so callers don't need to pre-check.
      expect(described_class.extension_allowed?("")).to be(false)
      expect(described_class.extension_allowed?(nil)).to be(false)
    end
  end

  describe ".hidden_path?" do
    # Rule: any path component (after splitting on '/') starting with '.' and
    # having length > 1 is hidden. This excludes the curdir token "." but
    # includes ".DS_Store", ".gitignore", ".git", etc.

    it "returns true for a top-level hidden file (.DS_Store)" do
      expect(described_class.hidden_path?(".DS_Store")).to be(true)
    end

    it "returns true for any top-level dotfile" do
      expect(described_class.hidden_path?(".gitignore")).to be(true)
    end

    it "returns true when a directory in the path is hidden (.git/HEAD)" do
      expect(described_class.hidden_path?(".git/HEAD")).to be(true)
    end

    it "returns true when a nested file is a dotfile (docs/.DS_Store)" do
      expect(described_class.hidden_path?("docs/.DS_Store")).to be(true)
    end

    it "returns false for a fully visible nested file" do
      expect(described_class.hidden_path?("docs/readme.md")).to be(false)
    end

    it "treats './readme.md' as visible (curdir token '.' is not a hidden segment)" do
      expect(described_class.hidden_path?("./readme.md")).to be(false)
    end

    it "returns false for an unqualified visible filename" do
      expect(described_class.hidden_path?("readme.md")).to be(false)
    end

    it "returns false for empty string and nil (helper does .to_s coercion)" do
      # Boundary pin: empty/nil paths split to [] so any? is false; the method
      # is null-safe so callers don't need to pre-check.
      expect(described_class.hidden_path?("")).to be(false)
      expect(described_class.hidden_path?(nil)).to be(false)
    end
  end

  describe "MAX_BYTE_SIZE constant" do
    it "is defined as 900_000 (matches bead 900KB literal)" do
      expect(described_class::MAX_BYTE_SIZE).to eq(900_000)
    end
  end

  describe ".too_large?" do
    it "returns false for a file at exactly the cap" do
      expect(described_class.too_large?(900_000)).to be(false)
    end

    it "returns true for a file 1 byte over the cap" do
      expect(described_class.too_large?(900_001)).to be(true)
    end

    it "returns false for a tiny file" do
      expect(described_class.too_large?(1)).to be(false)
    end

    it "returns false for byte_size: 0" do
      expect(described_class.too_large?(0)).to be(false)
    end

    it "returns false for negative byte_size (NOT a sanity-checker — controller's job)" do
      # Contract pin: too_large? answers "is byte_size > MAX_BYTE_SIZE?" and
      # nothing else. Negative inputs trivially fail that test, so the helper
      # returns false. Sanity-checking byte_size >= 0 is the controller's
      # responsibility — do not push that concern down into this predicate.
      expect(described_class.too_large?(-1)).to be(false)
      expect(described_class.too_large?(-1_000_000)).to be(false)
    end
  end

  describe ".binary_content?" do
    it "returns false for a pure ASCII string" do
      io = StringIO.new("hello world")
      expect(described_class.binary_content?(io)).to be(false)
    end

    it "returns true when an embedded NUL byte is present" do
      io = StringIO.new("hello\x00world")
      expect(described_class.binary_content?(io)).to be(true)
    end

    it "returns true for binary file magic with embedded NULs (PNG header)" do
      io = StringIO.new("\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR")
      expect(described_class.binary_content?(io)).to be(true)
    end

    it "rewinds the IO afterward so the caller can re-read (false case)" do
      io = StringIO.new("hello world")
      expect(io.pos).to eq(0)
      described_class.binary_content?(io)
      expect(io.pos).to eq(0)
    end

    it "rewinds even when sniff result is true" do
      io = StringIO.new("hello\x00world")
      expect(io.pos).to eq(0)
      described_class.binary_content?(io)
      expect(io.pos).to eq(0)
    end

    it "only inspects bytes within the head sniff window when no tail sniff applies" do
      # Head-only sniff: payload is 8193 bytes (just past head window) so
      # tail-sniff threshold (size > 2 * BINARY_SNIFF_BYTES = 16_384) does
      # NOT fire. NUL parked at index 8192 (one past head cutoff) is missed.
      payload = ("a" * described_class::BINARY_SNIFF_BYTES) + "\x00"
      io = StringIO.new(payload)
      expect(described_class.binary_content?(io)).to be(false)
    end

    it "detects a NUL byte that lands inside the first BINARY_SNIFF_BYTES bytes" do
      payload = ("a" * (described_class::BINARY_SNIFF_BYTES - 1)) + "\x00"
      io = StringIO.new(payload)
      expect(described_class.binary_content?(io)).to be(true)
    end

    it "tolerates a non-rewindable IO (does not raise; rewind guarded by respond_to? check)" do
      # Boundary pin: helper guards both `io.rewind` and `io.size` with
      # `respond_to?` checks so callers can pass minimal IO-like objects.
      # The fixture below responds only to :read; with no NUL in the head
      # window AND no :size (so tail-sniff is skipped), the result is false
      # and no NoMethodError leaks from the ensure block.
      non_rewindable_class = Class.new do
        def initialize(payload)
          @io = StringIO.new(payload)
        end

        def read(n = nil)
          @io.read(n)
        end
      end
      non_rewindable = non_rewindable_class.new("hello world")

      result = nil
      expect { result = described_class.binary_content?(non_rewindable) }.not_to raise_error
      expect(result).to be(false)
    end

    it "propagates an IO read error and still runs the ensure rewind without compounding the error" do
      # Boundary pin: when io.read raises mid-sniff, the helper does not swallow
      # the error. The ensure block still runs; because rewind is also defined
      # on this fixture, ensure does not raise on top of the original error.
      flaky_class = Class.new do
        def read(_n = nil)
          raise IOError, "disk gone"
        end

        def rewind
          nil
        end
      end
      flaky = flaky_class.new

      expect { described_class.binary_content?(flaky) }.to raise_error(IOError, "disk gone")
    end
  end

  describe ".binary_content? — expanded sniff window (T1)" do
    # Pin the BINARY_SNIFF_BYTES bump from 1024 to 8192 so the head-sniff
    # window is large enough to catch most binary payloads whose magic
    # bytes are not at offset 0. Tail-sniff covers large IOs whose payload
    # is text-like in the head but binary later.
    it "pins BINARY_SNIFF_BYTES at 8192" do
      expect(described_class::BINARY_SNIFF_BYTES).to eq(8192)
    end

    it "detects a NUL byte at index 8191 (last byte of head window)" do
      payload = ("a" * 8191) + "\x00"
      io = StringIO.new(payload)
      expect(described_class.binary_content?(io)).to be(true)
    end

    it "misses a NUL at index 8192 when IO is exactly 8193 bytes (just past head, below tail-sniff threshold)" do
      # Threshold rationale: tail-sniff fires when total IO size >
      # 2 * BINARY_SNIFF_BYTES (16_384). Below that, head-only is enough
      # because head + remaining < 2 * window.
      payload = ("a" * 8192) + "\x00"
      expect(payload.bytesize).to eq(8193)
      io = StringIO.new(payload)
      expect(described_class.binary_content?(io)).to be(false)
    end

    context "with a large IO (size > 2 * BINARY_SNIFF_BYTES) — tail sniff engages" do
      # Threshold pin: tail-sniff is engaged when total IO size > 16_384
      # (i.e. > 2 * 8192). When engaged, the LAST 1024 bytes are also
      # inspected. This catches binaries whose first 8 KiB are
      # text-shaped (e.g. embedded ASCII headers) but body is binary.
      it "detects a NUL near the end of a 100_000-byte IO (caught by tail sniff)" do
        bytes = "a" * 100_000
        bytes[99_500] = "\x00"
        io = StringIO.new(bytes)
        expect(described_class.binary_content?(io)).to be(true)
      end

      it "detects a NUL at the absolute final byte of a 100_000-byte IO (precise tail-window pin)" do
        # Mutation guard: catches off-by-N shifts in the tail-window calc
        # (e.g., io.seek(total_size - BINARY_TAIL_BYTES - K) where K > 0
        # would still pass the 99_500 spec above but miss the literal
        # last byte). Parking NUL at index 99_999 forces the seek to
        # land exactly on `total_size - BINARY_TAIL_BYTES`.
        payload = ("a" * 99_999) + "\x00"
        expect(payload.bytesize).to eq(100_000)
        io = StringIO.new(payload)
        expect(described_class.binary_content?(io)).to be(true)
      end

      it "returns false for a 100_000-byte all-ASCII IO (no NUL anywhere)" do
        io = StringIO.new("a" * 100_000)
        expect(described_class.binary_content?(io)).to be(false)
      end

      it "rewinds the IO afterward in the tail-sniff path" do
        bytes = "a" * 100_000
        bytes[99_500] = "\x00"
        io = StringIO.new(bytes)
        expect(io.pos).to eq(0)
        described_class.binary_content?(io)
        expect(io.pos).to eq(0)
      end

      it "rewinds the IO afterward in the tail-sniff path even when result is false" do
        io = StringIO.new("a" * 100_000)
        expect(io.pos).to eq(0)
        described_class.binary_content?(io)
        expect(io.pos).to eq(0)
      end

      it "does NOT engage tail sniff at the boundary size 16_384 (head-only suffices)" do
        # Boundary: size == 2 * BINARY_SNIFF_BYTES is NOT > threshold,
        # so tail sniff does not fire. A NUL inside the head window is
        # still caught; a NUL JUST past head (index 8192) is missed.
        payload = ("a" * 8192) + "\x00" + ("a" * 8191)
        expect(payload.bytesize).to eq(16_384)
        io = StringIO.new(payload)
        expect(described_class.binary_content?(io)).to be(false)
      end
    end
  end

  describe "soft delete" do
    let(:source_document) { described_class.create!(valid_attrs.merge(id: SecureRandom.uuid)) }

    describe "#soft_delete!" do
      it "sets deleted_at to a non-nil time" do
        expect { source_document.soft_delete! }
          .to change { source_document.reload.deleted_at }.from(nil)
        expect(source_document.deleted_at).to be_a(ActiveSupport::TimeWithZone).or be_a(Time)
      end

      it "purges the attached file blob (drops the bytes, keeps the metadata row)" do
        source_document.file.attach(
          io:           StringIO.new("hello world"),
          filename:     "readme.md",
          content_type: "text/markdown"
        )
        expect(source_document.file.attached?).to be(true)
        source_document.soft_delete!
        expect(source_document.reload.file.attached?).to be(false)
      end

      it "leaves the row findable via the bare relation (no default_scope)" do
        source_document.soft_delete!
        expect(described_class.where(id: source_document.id)).to exist
      end

      it "rolls back deleted_at when the file purge raises (atomic via transaction)" do
        source_document.file.attach(
          io:           StringIO.new("hello world"),
          filename:     "readme.md",
          content_type: "text/markdown"
        )
        allow(source_document.file).to receive(:purge).and_raise(StandardError.new("boom"))
        expect { source_document.soft_delete! }.to raise_error(StandardError, "boom")
        expect(source_document.reload.deleted_at).to be_nil
      end

      # Finding 6 (T1) — idempotency rewritten on top of the new contract:
      # in-memory state is correct after the first soft_delete! (Finding 2),
      # so we no longer need with_deleted.find or a fragile reload to spy
      # on the second invocation.
      it "is idempotent: a second call does not re-purge and leaves deleted_at unchanged (in-memory, no reload)" do
        source_document.file.attach(
          io:           StringIO.new("hello world"),
          filename:     "readme.md",
          content_type: "text/markdown"
        )

        # First call: tombstone + purge.
        source_document.soft_delete!
        first_deleted_at = source_document.deleted_at
        expect(first_deleted_at).not_to be_nil

        # Spy on BOTH purge surfaces of the same record before the second call.
        # Either branch (sync vs purge_later, per Finding 3) must be a no-op
        # on the second invocation.
        allow(source_document.file).to receive(:purge).and_call_original
        allow(source_document.file).to receive(:purge_later).and_call_original

        source_document.soft_delete!

        expect(source_document.file).not_to have_received(:purge)
        expect(source_document.file).not_to have_received(:purge_later)
        # In-memory check — Finding 2 guarantees deleted_at is set on the
        # in-memory record after the first call, so no reload is needed.
        expect(source_document.deleted_at).to eq(first_deleted_at)
      end
    end

    # F26 — concurrent soft_delete! idempotency on stale in-memory instances.
    #
    # The current guard `return if deleted_at.present?` reads the IN-MEMORY
    # attribute. When two callers each load the same row before either
    # commits a soft_delete!, the second instance has deleted_at: nil in
    # memory, passes the guard, and re-stamps deleted_at with a NEWER
    # timestamp — corrupting the audit trail.
    describe "concurrent soft_delete! idempotency" do
      it "does not overwrite deleted_at when a second stale instance calls soft_delete!" do
        # Load two separate in-memory instances of the same row. Both have
        # deleted_at: nil in memory.
        instance_a = described_class.find(source_document.id)
        instance_b = described_class.find(source_document.id)

        instance_a.soft_delete!
        first_deleted_at = described_class.find(instance_a.id).deleted_at
        expect(first_deleted_at).not_to be_nil

        # instance_b was loaded BEFORE instance_a's soft_delete! committed —
        # its in-memory deleted_at is still nil, so the in-memory guard
        # passes and the row is re-stamped. Contract: the second call must
        # detect the persisted tombstone and no-op.
        instance_b.soft_delete!
        second_deleted_at = described_class.find(instance_a.id).deleted_at

        expect(second_deleted_at).to eq(first_deleted_at)
      end

      it "syncs the in-memory deleted_at on the first caller to the exact DB-stamped value" do
        # Mutation guard: a regression that swaps `pick(:deleted_at)` for
        # `Time.current` (or any wrong column) would leave the in-memory
        # attribute drifted from the persisted DB value. Pin equality.
        instance_a = described_class.find(source_document.id)
        instance_a.soft_delete!
        db_deleted_at = described_class.where(id: instance_a.id).pick(:deleted_at)
        expect(instance_a.deleted_at).to eq(db_deleted_at)
      end

      it "preserves child source_extractions deleted_at on a second stale call" do
        # Mutation guard: a regression that drops the `WHERE deleted_at IS NULL`
        # filter on the cascade UPDATE would re-stamp children with a fresh
        # timestamp on every call. Pins child idempotency too.
        instance_a = described_class.find(source_document.id)
        instance_b = described_class.find(source_document.id)
        child = SourceExtraction.create!(
          source_document:   source_document,
          extractor_version: "x:1.0",
          status:            "pending"
        )

        instance_a.soft_delete!
        first_child_deleted_at = SourceExtraction.unscoped.find(child.id).deleted_at
        expect(first_child_deleted_at).not_to be_nil

        instance_b.soft_delete!
        second_child_deleted_at = SourceExtraction.unscoped.find(child.id).deleted_at

        expect(second_child_deleted_at).to eq(first_child_deleted_at)
      end
    end

    # F27 — ActiveStorage::PurgeJob must defer enqueue until after the
    # surrounding transaction commits. Bird's Solid Queue uses a separate
    # database (bird_<env>_queue), so the enqueue INSERT is not part of the
    # main transaction. Without enqueue_after_transaction_commit, a rollback
    # leaves the metadata row alive but the purge job still fires and
    # permanently destroys the blob bytes.
    describe "ActiveStorage::PurgeJob transaction safety (F27)" do
      it "has enqueue_after_transaction_commit set to :always" do
        expect(ActiveStorage::PurgeJob.enqueue_after_transaction_commit).to eq(:always)
      end
    end

    describe ".live scope" do
      it "excludes records with non-nil deleted_at" do
        source_document.soft_delete!
        expect(described_class.live.where(id: source_document.id)).not_to exist
      end

      it "includes records with nil deleted_at" do
        source_document # touch
        expect(described_class.live.where(id: source_document.id)).to exist
      end
    end

    describe "bare relation surfaces tombstones" do
      it "returns soft-deleted rows alongside live ones" do
        source_document.soft_delete!
        live = described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, relative_path: "another.md"))
        ids = described_class.pluck(:id)
        expect(ids).to include(source_document.id, live.id)
      end
    end
  end
  # ---------------------------------------------------------------------------
  # T1 (papercuts group H) — soft-delete contract hardening
  #
  # Six findings from the architect review of #soft_delete!:
  #   F1: scope :live replaces default_scope
  #   F2: in-memory state sync after update_columns
  #   F3: conditional purge based on ActiveStorage backend
  #   F4: cascade soft-delete to SourceExtraction children
  #   F5: with_deleted is removed; SourceDocument.find works on tombstones
  #   F6: idempotency test rewrite (applied above to the existing #soft_delete!
  #       describe — see "is idempotent: a second call does not re-purge ...")
  # ---------------------------------------------------------------------------

  # rubocop:disable RSpec/MultipleMemoizedHelpers
  describe "scope :live (Finding 1 — replaces default_scope)" do
    let!(:live_record) do
      described_class.create!(
        valid_attrs.merge(id: SecureRandom.uuid, relative_path: "live.md", content_hash: "a" * 64)
      )
    end
    let!(:tombstoned_record) do
      record = described_class.create!(
        valid_attrs.merge(id: SecureRandom.uuid, relative_path: "tombstoned.md", content_hash: "b" * 64)
      )
      record.soft_delete!
      record
    end

    it "responds to .live as a public class scope" do
      # Pin the scope is named explicitly — not aliased through default_scope.
      expect(described_class).to respond_to(:live)
    end

    it ".live returns only records where deleted_at IS NULL" do
      ids = described_class.live.pluck(:id)
      expect(ids).to include(live_record.id)
      expect(ids).not_to include(tombstoned_record.id)
    end

    it ".all returns ALL records including tombstoned ones (no default_scope filter)" do
      # Currently fails: default_scope filters tombstoned rows out of .all.
      # After Finding 1 lands, .all is the bare relation and includes them.
      ids = described_class.all.pluck(:id)
      expect(ids).to include(live_record.id, tombstoned_record.id)
    end

    it ".find on a soft-deleted id returns the tombstoned record (does not raise)" do
      # Currently fails: default_scope causes find to raise RecordNotFound
      # on a soft-deleted id.
      result = nil
      expect { result = described_class.find(tombstoned_record.id) }.not_to raise_error
      expect(result).to be_a(described_class)
      expect(result.id).to eq(tombstoned_record.id)
      expect(result.deleted_at).not_to be_nil
    end

    it "a bare LEFT OUTER JOIN does not silently drop tombstoned rows" do
      # Pin: the bare relation includes tombstones, so a LEFT JOIN against
      # source_extractions does not lose them. With default_scope present,
      # this filtering happens implicitly and would break joins/exports
      # that legitimately need tombstones surfaced.
      tombstoned_count = described_class
        .left_outer_joins(:source_extractions)
        .where(id: [ live_record.id, tombstoned_record.id ])
        .pluck(:id)
        .uniq
        .count
      expect(tombstoned_count).to eq(2)
    end

    it "an includes-eager-load query does not silently drop tombstoned rows" do
      # Pin same property as above on the eager-load path: includes(...)
      # against the bare relation must surface tombstones.
      ids = described_class
        .includes(:source_extractions)
        .where(id: [ live_record.id, tombstoned_record.id ])
        .pluck(:id)
      expect(ids).to include(live_record.id, tombstoned_record.id)
    end

    it ".live followed by .where chains correctly (returns live only)" do
      ids = described_class.live.where(id: [ live_record.id, tombstoned_record.id ]).pluck(:id)
      expect(ids).to eq([ live_record.id ])
    end
  end

  describe "#soft_delete! in-memory state sync (Finding 2)" do
    let(:source_document) do
      described_class.create!(valid_attrs.merge(id: SecureRandom.uuid))
    end

    it "sets the in-memory deleted_at attribute immediately (no reload required)" do
      # Currently fails: update_columns persists to DB but skips dirty
      # tracking, so the in-memory record's deleted_at remains nil until
      # a manual reload. Finding 2 requires the in-memory attribute to
      # reflect the persisted value after the call.
      expect(source_document.deleted_at).to be_nil
      source_document.soft_delete!
      expect(source_document.deleted_at).not_to be_nil
      expect(source_document.deleted_at).to be_a(ActiveSupport::TimeWithZone).or be_a(Time)
    end

    it "does not mark the record as dirty after soft_delete! (state is in sync)" do
      # If the in-memory sync is implemented via assign_attributes without
      # clearing changes, the record would appear dirty afterward. The
      # contract is stronger: the record is in sync with the DB.
      source_document.soft_delete!
      expect(source_document.changed?).to be(false)
    end

    it "a subsequent update! on a different field does NOT un-tombstone the row" do
      # Pin: after soft_delete!, calling update!(other_field) must preserve
      # deleted_at. With the current code, the in-memory deleted_at is nil
      # after soft_delete!, so AR may write nil back when persisting other
      # changes — flipping the row from tombstoned to live.
      source_document.soft_delete!
      expected_deleted_at = source_document.deleted_at
      expect(expected_deleted_at).not_to be_nil

      source_document.update!(filename: "updated.md")

      # Reload from DB and verify the row is still tombstoned.
      reloaded = described_class.unscoped.find(source_document.id)
      expect(reloaded.deleted_at).not_to be_nil
      expect(reloaded.deleted_at).to be_within(1.second).of(expected_deleted_at)
      expect(reloaded.filename).to eq("updated.md")
    end
  end

  describe "#soft_delete! conditional purge by ActiveStorage backend (Finding 3)" do
    let(:source_document) do
      record = described_class.create!(valid_attrs.merge(id: SecureRandom.uuid))
      record.file.attach(
        io:           StringIO.new("hello world"),
        filename:     "readme.md",
        content_type: "text/markdown"
      )
      record
    end

    context "when AS backend is the postgresql service" do
      it "calls file.purge synchronously (not purge_later)" do
        # Test env uses :postgresql, so the service IS PostgreSQLService.
        # Pin: synchronous purge is taken on this branch.
        expect(ActiveStorage::Blob.service.class.name).to match(/PostgreSQL/i)

        allow(source_document.file).to receive(:purge).and_call_original
        allow(source_document.file).to receive(:purge_later).and_call_original

        source_document.soft_delete!

        expect(source_document.file).to have_received(:purge).once
        expect(source_document.file).not_to have_received(:purge_later)
      end
    end

    context "when AS backend is NOT the postgresql service" do
      it "calls file.purge_later (not purge)" do
        # The file is attached BEFORE we lie about the service. Then stub
        # the is_a? predicate so the model picks the non-pg branch.
        # We do not replace the actual service object (attach already used
        # the real PostgreSQL service); we only override the predicate the
        # model uses to decide.
        real_service = ActiveStorage::Blob.service
        allow(real_service).to receive(:is_a?).and_call_original
        allow(real_service).to receive(:is_a?)
          .with(ActiveStorage::Service::PostgreSQLService).and_return(false)

        allow(source_document.file).to receive(:purge).and_call_original
        allow(source_document.file).to receive(:purge_later).and_return(nil)

        source_document.soft_delete!

        expect(source_document.file).to have_received(:purge_later).once
        expect(source_document.file).not_to have_received(:purge)
      end
    end

    context "when the transaction rolls back before purge completes" do
      it "does not purge the file when the transaction rolls back after the DB write" do
        # Pin: if anything between the in-memory sync and the purge raises and
        # rolls back the transaction, the file is NOT purged. This protects
        # against half-applied state where the row is restored but bytes
        # are gone.
        allow(source_document).to receive(:clear_changes_information).and_wrap_original do |orig, *args, **kw|
          orig.call(*args, **kw)
          raise ActiveRecord::Rollback, "force rollback after in-memory sync"
        end
        allow(source_document.file).to receive(:purge).and_call_original
        allow(source_document.file).to receive(:purge_later).and_call_original

        # ActiveRecord::Rollback is swallowed by the transaction block — no
        # exception leaks; just nothing persists and nothing purges.
        expect { source_document.soft_delete! }.not_to raise_error

        expect(source_document.file).not_to have_received(:purge)
        expect(source_document.file).not_to have_received(:purge_later)
        # Row remains live.
        expect(described_class.unscoped.find(source_document.id).deleted_at).to be_nil
      end
    end

    # F33 (C12): when the surrounding transaction rolls back on the non-PG
    # branch, ActiveStorage::PurgeJob must NOT be enqueued.
    #
    # enqueue_after_transaction_commit = :always (set in
    # config/initializers/active_storage_purge_job.rb) means purge_later
    # defers the enqueue until AFTER commit, so it cannot raise inside the
    # transaction. The meaningful contract is: a rolled-back transaction
    # must not leave a stale PurgeJob in the queue.
    context "when the transaction rolls back on the purge_later branch (F33)" do
      include ActiveJob::TestHelper

      it "does not enqueue ActiveStorage::PurgeJob when the wrapping transaction is rolled back" do
        # Force the non-PG branch so soft_delete! would call purge_later.
        real_service = ActiveStorage::Blob.service
        allow(real_service).to receive(:is_a?).and_call_original
        allow(real_service).to receive(:is_a?)
          .with(ActiveStorage::Service::PostgreSQLService).and_return(false)

        # Wrap soft_delete! in a transaction that rolls back — enqueue_after_
        # transaction_commit means PurgeJob is only enqueued on commit, so
        # a rollback must leave the queue clean.
        expect do
          ActiveRecord::Base.transaction do
            source_document.soft_delete!
            raise ActiveRecord::Rollback
          end
        end.not_to have_enqueued_job(ActiveStorage::PurgeJob)
      end
    end
  end

  describe "#soft_delete! cascade to SourceExtraction children (Finding 4)" do
    let(:source_document) do
      described_class.create!(valid_attrs.merge(id: SecureRandom.uuid))
    end

    it "exposes a has_many :source_extractions association" do
      assoc = described_class.reflect_on_association(:source_extractions)
      expect(assoc).not_to be_nil
      expect(assoc.macro).to eq(:has_many)
    end

    it "soft-deletes all child source_extractions when the parent is soft-deleted" do
      child_a = SourceExtraction.create!(
        source_document:   source_document,
        extractor_version: "x:1.0",
        status:            "pending"
      )
      child_b = SourceExtraction.create!(
        source_document:   source_document,
        extractor_version: "x:1.0",
        status:            "pending"
      )

      source_document.soft_delete!

      expect(SourceExtraction.unscoped.find(child_a.id).deleted_at).not_to be_nil
      expect(SourceExtraction.unscoped.find(child_b.id).deleted_at).not_to be_nil
    end

    it "does not re-stamp deleted_at on a child that was already tombstoned" do
      already_tombstoned = SourceExtraction.create!(
        source_document:   source_document,
        extractor_version: "x:1.0",
        status:            "pending",
        deleted_at:        2.days.ago
      )
      original_deleted_at = SourceExtraction.unscoped.find(already_tombstoned.id).deleted_at
      expect(original_deleted_at).not_to be_nil

      source_document.soft_delete!

      reloaded = SourceExtraction.unscoped.find(already_tombstoned.id).deleted_at
      expect(reloaded).to be_within(1.second).of(original_deleted_at)
    end

    it "source_document.source_extractions (bare association) returns ALL extractions including tombstoned" do
      live_child = SourceExtraction.create!(
        source_document:   source_document,
        extractor_version: "x:1.0",
        status:            "pending"
      )
      dead_child = SourceExtraction.create!(
        source_document:   source_document,
        extractor_version: "x:1.0",
        status:            "pending",
        deleted_at:        Time.current
      )

      ids = source_document.source_extractions.pluck(:id)
      expect(ids).to include(live_child.id, dead_child.id)
    end

    it "source_document.source_extractions.live returns only non-tombstoned extractions" do
      live_child = SourceExtraction.create!(
        source_document:   source_document,
        extractor_version: "x:1.0",
        status:            "pending"
      )
      dead_child = SourceExtraction.create!(
        source_document:   source_document,
        extractor_version: "x:1.0",
        status:            "pending",
        deleted_at:        Time.current
      )

      ids = source_document.source_extractions.live.pluck(:id)
      expect(ids).to include(live_child.id)
      expect(ids).not_to include(dead_child.id)
    end

    it "source_extractions table has a deleted_at column (timestamptz, nullable)" do
      column = SourceExtraction.column_for_attribute(:deleted_at)
      expect(column).to be_present
      expect(column.sql_type_metadata.sql_type).to match(/timestamp/i)
      expect(column.null).to be(true)
    end

    # F34 (C12): cascade UPDATE must succeed when zero children exist.
    # `source_extractions.where(...).update_all(...)` with no matches returns 0
    # rows — must not raise and must not block the parent's tombstone write.
    # Without this pin, a regression that introduced an `expect(rows).to be > 0`
    # guard inside soft_delete! would silently break orphan-doc deletion.
    context "when the document has no SourceExtraction children (F34)" do
      it "does not raise" do
        expect(source_document.source_extractions.count).to eq(0)
        expect { source_document.soft_delete! }.not_to raise_error
      end

      it "stamps deleted_at on the parent" do
        expect(source_document.source_extractions.count).to eq(0)
        source_document.soft_delete!
        reloaded = described_class.unscoped.find(source_document.id)
        expect(reloaded.deleted_at).not_to be_nil
      end

      it "removes the parent from the .live scope" do
        source_document.soft_delete!
        expect(described_class.live.where(id: source_document.id)).not_to exist
      end
    end
  end

  describe ".with_deleted is removed (Finding 5)" do
    it "no longer responds to :with_deleted" do
      # Currently fails: with_deleted is defined as `def self.with_deleted; unscoped; end`.
      # After Finding 5 + Finding 1, callers use .all or .unscoped directly.
      expect(described_class).not_to respond_to(:with_deleted)
    end

    it ".find returns the tombstoned record (no with_deleted needed)" do
      record = described_class.create!(
        valid_attrs.merge(id: SecureRandom.uuid, relative_path: "tombstoned-find.md")
      )
      record.soft_delete!

      result = nil
      expect { result = described_class.find(record.id) }.not_to raise_error
      expect(result.id).to eq(record.id)
      expect(result.deleted_at).not_to be_nil
    end
  end
  # rubocop:enable RSpec/MultipleMemoizedHelpers

  describe "ActiveStorage attachment" do
    let(:source_document) { described_class.create!(valid_attrs.merge(id: SecureRandom.uuid)) }

    it "responds to :file via has_one_attached" do
      expect(source_document).to respond_to(:file)
    end

    it "is not attached on a freshly-created record" do
      expect(source_document.file.attached?).to be(false)
    end

    it "becomes attached after #attach" do
      source_document.file.attach(
        io:           StringIO.new("hello"),
        filename:     "readme.md",
        content_type: "text/markdown"
      )
      expect(source_document.file.attached?).to be(true)
    end

    it "becomes unattached after #purge" do
      source_document.file.attach(
        io:           StringIO.new("hello"),
        filename:     "readme.md",
        content_type: "text/markdown"
      )
      source_document.file.purge
      expect(source_document.reload.file.attached?).to be(false)
    end
  end

  # rubocop:disable RSpec/MultipleMemoizedHelpers -- inherits valid_attrs scaffold from outer file scope
  describe ".find_by_hash_in_project" do
    let(:hash_a) { "a" * 64 }
    let(:hash_b) { "b" * 64 }

    it "returns the record when one exists in the same project" do
      record = described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: hash_a))
      result = described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: hash_a)
      expect(result).to eq(record)
    end

    it "returns nil when no record exists with that hash in the project" do
      described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: hash_a))
      result = described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: hash_b)
      expect(result).to be_nil
    end

    it "returns nil when only a different project has that hash (project-scoped)" do
      described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: hash_a))
      other_project = SecureRandom.uuid
      result = described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: other_project, content_hash: hash_a)
      expect(result).to be_nil
    end

    it "returns nil when the matching record has been soft-deleted (default_scope filter)" do
      record = described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: hash_a))
      record.soft_delete!
      result = described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: hash_a)
      expect(result).to be_nil
    end

    it "returns nil when a record exists for a different tenant (tenant-isolation guard)" do
      other_tenant = Tenant.create!(id: SecureRandom.uuid, slug: "t-#{SecureRandom.hex(4)}", name: "Other Tenant")
      described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: hash_a, tenant_id: other_tenant.id))
      result = described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: hash_a)
      expect(result).to be_nil
    end

    context "with an invalid input (T1 hardening, query layer must short-circuit)" do
      # Pin: the query layer must re-validate inputs and short-circuit to
      # nil rather than emit a SQL query with garbage. Closes the bypass
      # where a caller could pass `content_hash: ""` and accidentally hit
      # any row whose hash is unset (NULL handling aside, the principle is:
      # bad inputs never reach SQL).
      it "returns nil when content_hash is nil even if a NULL-hash row exists in the same project" do
        # A NULL content_hash is a valid persisted state (pending/skipped
        # pre-sniff). The query MUST NOT collapse `content_hash: nil`
        # input into a SQL match against the NULL-hash row — that is the
        # bypass we are closing.
        described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: nil))
        expect(
          described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: nil)
        ).to be_nil
      end

      it "returns nil when content_hash is empty string" do
        described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: hash_a))
        expect(
          described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: "")
        ).to be_nil
      end

      it "returns nil when content_hash is whitespace" do
        described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: hash_a))
        expect(
          described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: "   ")
        ).to be_nil
      end

      it "returns nil when content_hash has uppercase hex (must be lowercase 64-char hex)" do
        expect(
          described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: "A" * 64)
        ).to be_nil
      end

      it "returns nil when content_hash has non-hex chars" do
        expect(
          described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: "g" * 64)
        ).to be_nil
      end

      it "returns nil when content_hash is too short (63 chars)" do
        expect(
          described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: "a" * 63)
        ).to be_nil
      end

      it "returns nil when content_hash is too long (65 chars)" do
        expect(
          described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: "a" * 65)
        ).to be_nil
      end

      it "returns nil when project_id is nil" do
        described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: hash_a))
        expect(
          described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: nil, content_hash: hash_a)
        ).to be_nil
      end

      it "returns nil when project_id is an empty string" do
        described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: hash_a))
        expect(
          described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: "", content_hash: hash_a)
        ).to be_nil
      end

      it "returns the record when both inputs are valid (regression sanity check)" do
        record = described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: hash_a))
        expect(
          described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: hash_a)
        ).to eq(record)
      end

      it "still finds the original live row after a unique-violation insert is rejected (composite-uniqueness regression)" do
        # Pin: the T1 composite unique partial index rejects a second live
        # row at the same (project_id, content_hash); the helper continues
        # to return the FIRST (still-live) row, not nil. Guards a future
        # GREEN that mistakenly cached a stale-or-empty result after the
        # rejected insert.
        record = described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: hash_a))
        expect do
          described_class.create!(
            valid_attrs.merge(id: SecureRandom.uuid, relative_path: "dup.md", content_hash: hash_a)
          )
        end.to raise_error(ActiveRecord::RecordNotUnique)
        expect(
          described_class.find_by_hash_in_project(tenant_id: test_tenant.id, project_id: project_id, content_hash: hash_a)
        ).to eq(record)
      end

      it "does NOT short-circuit on project_id shape — only on blank? — and DOES reach the DB for a non-UUID-shaped project_id" do
        # Mutation guard: pins the asymmetry between the two inputs.
        # content_hash gets a strict 64-char lowercase hex shape check
        # (because content_hash is owned by this app and we know its
        # shape contract). project_id is a soft reference to Brain's
        # canonical projects table, so we do NOT impose a UUID shape
        # check at the query layer — the DB cast yields nil for any
        # non-matching value.
        #
        # We pin this by counting SELECTs against source_documents:
        # a non-blank project_id of any shape MUST reach SQL. A future
        # GREEN that adds a UUID regex short-circuit would issue 0
        # SELECTs and fail this assertion.
        described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, content_hash: hash_a))

        select_count = 0
        sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
          sql = payload[:sql]
          select_count += 1 if sql.is_a?(String) && sql.match?(/SELECT.*source_documents/i)
        end

        begin
          result = described_class.find_by_hash_in_project(
            tenant_id: test_tenant.id, project_id: "definitely-not-a-uuid", content_hash: hash_a
          )
        ensure
          ActiveSupport::Notifications.unsubscribe(sub)
        end

        expect(result).to be_nil
        expect(select_count).to be >= 1,
          "expected find_by_hash_in_project to reach SQL even for non-UUID-shaped project_id; got 0 SELECTs"
      end
    end
  end
  # rubocop:enable RSpec/MultipleMemoizedHelpers

  # rubocop:disable RSpec/MultipleMemoizedHelpers -- inherits test_tenant + outer scaffolds
  describe "schema-level hardening (T1)" do
    let(:connection) { ActiveRecord::Base.connection }
    let(:indexes)    { connection.indexes(described_class.table_name) }

    describe "composite unique partial index on (tenant_id, project_id, content_hash)" do
      # F28: index was widened from (project_id, content_hash) to
      # (tenant_id, project_id, content_hash) in 20260502000002 so a
      # cross-tenant content_hash collision no longer fires RecordNotUnique
      # against the second tenant's insert.
      let(:expected_cols) { [ "tenant_id", "project_id", "content_hash" ] }

      it "exists with unique=true" do
        composite = indexes.find { |i| i.columns == expected_cols }
        expect(composite).not_to be_nil,
          "expected a composite index on #{expected_cols.inspect}; found columns=#{indexes.map(&:columns).inspect}"
        expect(composite.unique).to be(true)
      end

      it "is partial (has a where clause)" do
        composite = indexes.find { |i| i.columns == expected_cols }
        expect(composite&.where).to be_a(String).and(be_present)
      end

      it "where clause excludes soft-deleted rows AND null content_hash rows" do
        composite = indexes.find { |i| i.columns == expected_cols }
        expect(composite&.where).to include("deleted_at"),
          "expected partial index where to mention deleted_at; got #{composite&.where.inspect}"
        expect(composite&.where).to include("content_hash"),
          "expected partial index where to mention content_hash IS NOT NULL; got #{composite&.where.inspect}"
      end
    end

    describe "status index" do
      it "exists on column status (non-partial)" do
        status_index = indexes.find { |i| i.columns == [ "status" ] }
        expect(status_index).not_to be_nil,
          "expected an index on column status; got #{indexes.map(&:columns).inspect}"
      end
    end

    # rubocop:disable RSpec/MultipleMemoizedHelpers -- inherits valid_attrs / connection scaffolds
    describe "status CHECK constraint" do
      let(:check_constraints) { connection.check_constraints(described_class.table_name) }

      it "includes a CHECK constraint mentioning all 5 valid statuses" do
        joined = check_constraints.map(&:expression).join(" || ")
        %w[pending extracting completed failed skipped].each do |status|
          expect(joined).to include(status),
            "expected a CHECK constraint listing status=#{status.inspect}; got #{joined.inspect}"
        end
      end

      it "rejects an INSERT with a non-allowlisted status (raises StatementInvalid)" do
        # Supply tenant_id and matching GUC so RLS WITH CHECK
        # passes; the assertion under test is the CHECK constraint on status,
        # not the RLS policy.
        tenant = create(:tenant)
        conn = ActiveRecord::Base.connection
        conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(tenant.id.to_s)}, false)")
        expect do
          conn.execute(
            <<~SQL
              INSERT INTO source_documents
                (id, project_id, tenant_id, filename, relative_path, mime_type, byte_size, status, created_at, updated_at)
              VALUES
                (gen_random_uuid(), gen_random_uuid(), '#{tenant.id}', 'x', 'x', 'text/plain', 1, 'garbage', NOW(), NOW())
            SQL
          )
        end.to raise_error(ActiveRecord::StatementInvalid)
      end
    end

    describe "dedup race protection (composite unique partial index)" do
      let(:proj_id)   { SecureRandom.uuid }
      let(:tenant_a)  { SecureRandom.uuid }
      let(:tenant_b)  { SecureRandom.uuid }
      let(:hash)      { "a" * 64 }

      def insert_row(content_hash:, deleted_at: nil, project_id: proj_id, tenant_id: tenant_a, relative_path: SecureRandom.hex(4))
        deleted_at_sql = deleted_at.nil? ? "NULL" : "NOW()"
        hash_sql       = content_hash.nil? ? "NULL" : "'#{content_hash}'"
        conn = ActiveRecord::Base.connection
        conn.execute("SELECT set_config('app.tenant_id', #{conn.quote(tenant_id.to_s)}, false)")
        conn.execute(<<~SQL)
          INSERT INTO source_documents
            (id, tenant_id, project_id, filename, relative_path, mime_type, byte_size, content_hash, status, deleted_at, created_at, updated_at)
          VALUES
            (gen_random_uuid(), '#{tenant_id}', '#{project_id}', 'f', '#{relative_path}', 'text/plain', 1, #{hash_sql}, 'pending', #{deleted_at_sql}, NOW(), NOW())
        SQL
      end

      it "rejects two live rows with the same (tenant_id, project_id, content_hash)" do
        insert_row(content_hash: hash)
        expect { insert_row(content_hash: hash) }
          .to raise_error(ActiveRecord::RecordNotUnique)
      end

      it "allows a live row to coexist with a soft-deleted row at the same (tenant_id, project_id, content_hash)" do
        insert_row(content_hash: hash, deleted_at: Time.current)
        expect { insert_row(content_hash: hash) }.not_to raise_error
      end

      it "allows two rows in the same (tenant, project) with different content_hash values" do
        insert_row(content_hash: hash)
        expect { insert_row(content_hash: "b" * 64) }.not_to raise_error
      end

      it "allows two live rows in the same (tenant, project) with NULL content_hash (partial index excludes NULLs)" do
        insert_row(content_hash: nil)
        expect { insert_row(content_hash: nil) }.not_to raise_error
      end

      it "allows two live rows in different tenants with the same (project_id, content_hash) — F28 cross-tenant isolation" do
        insert_row(content_hash: hash, tenant_id: tenant_a)
        expect { insert_row(content_hash: hash, tenant_id: tenant_b) }.not_to raise_error
      end
    end
    # rubocop:enable RSpec/MultipleMemoizedHelpers
  end
  # rubocop:enable RSpec/MultipleMemoizedHelpers

  # ---------------------------------------------------------------------------
  # tenant_id denormalized on the row
  # ---------------------------------------------------------------------------
  describe "tenant_id" do
    it "validates presence of tenant_id" do
      # Column is nullable at the DB level (backfill promotes it),
      # but the model must enforce presence to prevent stale/unset rows from
      # landing in the wrong tenant via ENV fallback.
      doc = described_class.new(valid_attrs.merge(tenant_id: nil))
      expect(doc).not_to be_valid
      expect(doc.errors[:tenant_id]).to be_present
    end

    it "is valid when tenant_id is a UUID string" do
      tenant = Tenant.create!(id: SecureRandom.uuid, slug: "t-#{SecureRandom.hex(4)}", name: "T")
      doc = described_class.new(valid_attrs.merge(tenant_id: tenant.id))
      expect(doc).to be_valid
    end

    it "associates with a Tenant via belongs_to" do
      expect(described_class.reflect_on_association(:tenant)).to be_present
      expect(described_class.reflect_on_association(:tenant).macro).to eq(:belongs_to)
    end

    it "has a UUID tenant_id column" do
      expect(described_class.column_for_attribute(:tenant_id).sql_type_metadata.sql_type)
        .to match(/uuid/i)
    end

    it "indexes tenant_id" do
      indexes = ActiveRecord::Base.connection.indexes(described_class.table_name)
      expect(indexes.map(&:columns)).to include([ "tenant_id" ])
    end

    it "resolves the associated Tenant record via the belongs_to" do
      tenant = Tenant.create!(id: SecureRandom.uuid, slug: "t-#{SecureRandom.hex(4)}", name: "T2")
      doc = described_class.create!(valid_attrs.merge(id: SecureRandom.uuid, tenant_id: tenant.id))
      expect(doc.tenant).to eq(tenant)
    end
  end

  describe "gen_random_uuid primary-key default" do
    # The migration sets `default: -> { "gen_random_uuid()" }` on id. The
    # factory always supplies an explicit id, so the DB-level default is
    # never exercised by factory-driven tests. Pin it directly: creating a
    # row WITHOUT specifying id must yield a populated UUID-shaped id from
    # the database default.
    it "populates id with a UUID-shaped value when no id is specified" do
      record = described_class.create!(
        tenant_id:     create(:tenant).id,
        project_id:    SecureRandom.uuid,
        filename:      "x.md",
        relative_path: "x.md",
        mime_type:     "text/markdown",
        byte_size:     1
      )
      expect(record.id).to be_present
      expect(record.id).to match(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/)
    end
  end
end
