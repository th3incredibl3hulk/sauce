# frozen_string_literal: true

# RED specs for folder upload UI controller.
#
# Target: SourceDocumentsController#create — POST /projects/:project_id/notes/upload
#
# Param-name choice (documented for GREEN):
#   - Files: `notes[]` — multipart array of UploadedFile.
#   - Relative paths: `relative_paths[]` — parallel string array. Each
#     index maps 1:1 to `notes[index]`. The browser populates this from
#     `webkitRelativePath` on the File object via Stimulus.
#     If GREEN prefers `paths[]`, both names should be searched and rejected
#     consistently. We commit to `relative_paths[]` here.
#
# Auth helper mirrored: FinchTenantSetup + BrainStub (same as
# spec/requests/projects_spec.rb).
#
# Skip-reason strings used (must match GREEN exactly):
#   - "duplicate content_hash"
#   - "extension not allowed"
#   - "file too large"
#   - "hidden file"
#   - "binary content"
# These are author-defined for this bead. SourceDocument model has predicate
# methods (extension_allowed?, hidden_path?, too_large?, binary_content?) but
# does NOT define canonical skip_reason strings — they are minted in the
# controller. GREEN must use the strings asserted in this spec.
#
# TODO: designer pass on the skipped-banner UI is out of scope.
require "rails_helper"

RSpec.describe "SourceDocuments upload requests", type: :request do
  include BrainStub
  include FinchTenantSetup

  let(:project_id) { "aaa00000-0000-0000-0000-000000000001" }
  let(:project_payload) do
    { "id" => project_id, "name" => "Upload Project", "description" => "for upload tests" }
  end

  before do
    sign_in
    stub_brain_get_project(id: project_id, returning: project_payload)
  end

  # Build a Rack::Test::UploadedFile from a string body. Writes to a real
  # tempfile so the controller can stream Digest::SHA256.file from the path.
  def upload_file(filename:, content:, content_type: "text/plain")
    tf = Tempfile.new([ "upload", File.extname(filename) ])
    tf.binmode
    tf.write(content)
    tf.rewind
    Rack::Test::UploadedFile.new(tf.path, content_type, true, original_filename: filename)
  end

  # ---------------------------------------------------------------------------
  # Happy path: mixed allowlist + skipped + binary + hidden
  # ---------------------------------------------------------------------------
  # rubocop:disable RSpec/MultipleMemoizedHelpers
  # The "mixed file batch" scenario asserts the full skip-rule chain in one
  # request (allowed/skipped/binary/hidden/oversize/dedup). Each branch
  # needs its own labeled fixture body for the assertion error messages
  # to identify which rule failed. Splitting this into smaller groups
  # would duplicate the request setup without adding clarity.
  describe "POST /projects/:project_id/notes/upload — mixed file batch" do
    let(:md_body)    { "# heading\n\nbody text\n" }
    let(:txt_body)   { "plain text content\n" }
    let(:png_body)   { "\x89PNG\r\n\x1a\n" + ("a" * 100) }
    let(:dsstore)    { "Bud1\x00\x00" + ("z" * 50) }
    let(:huge_body)  { "a" * (SourceDocument::MAX_BYTE_SIZE + 1) }
    let(:binary_txt) { "head\x00with\x00nulls" + ("a" * 100) }

    let(:files) do
      [
        upload_file(filename: "good.md",      content: md_body,    content_type: "text/markdown"),
        upload_file(filename: "good.txt",     content: txt_body,   content_type: "text/plain"),
        upload_file(filename: "image.png",    content: png_body,   content_type: "image/png"),
        upload_file(filename: ".DS_Store",    content: dsstore,    content_type: "application/octet-stream"),
        upload_file(filename: "huge.md",      content: huge_body,  content_type: "text/markdown"),
        upload_file(filename: "fake.txt",     content: binary_txt, content_type: "text/plain")
      ]
    end

    let(:relative_paths) do
      [ "good.md", "subdir/good.txt", "assets/image.png", ".DS_Store", "huge.md", "fake.txt" ]
    end

    def do_post
      post "/projects/#{project_id}/notes/upload",
           params: { notes: files, relative_paths: relative_paths }
    end

    it "writes one source_document row per uploaded file (6 total)" do
      expect { do_post }.to change(SourceDocument, :count).by(6)
    end

    it "marks the .md file as pending (not skipped)" do
      do_post
      doc = SourceDocument.find_by(filename: "good.md")
      expect(doc.status).to eq("pending")
    end

    it "marks the .md file with no skip_reason" do
      do_post
      doc = SourceDocument.find_by(filename: "good.md")
      expect(doc.skip_reason).to be_nil
    end

    it "marks the .txt file as pending (not skipped)" do
      do_post
      doc = SourceDocument.find_by(filename: "good.txt")
      expect(doc.status).to eq("pending")
    end

    it "skips the .png with skip_reason 'extension not allowed'" do
      do_post
      doc = SourceDocument.find_by(filename: "image.png")
      expect(doc.status).to eq("skipped")
      expect(doc.skip_reason).to eq("extension not allowed")
    end

    it "skips the hidden .DS_Store with skip_reason 'hidden file'" do
      do_post
      doc = SourceDocument.find_by(filename: ".DS_Store")
      expect(doc.status).to eq("skipped")
      expect(doc.skip_reason).to eq("hidden file")
    end

    it "skips the oversized .md with skip_reason 'file too large'" do
      do_post
      doc = SourceDocument.find_by(filename: "huge.md")
      expect(doc.status).to eq("skipped")
      expect(doc.skip_reason).to eq("file too large")
    end

    it "skips the binary-masquerading .txt with skip_reason 'binary content'" do
      do_post
      doc = SourceDocument.find_by(filename: "fake.txt")
      expect(doc.status).to eq("skipped")
      expect(doc.skip_reason).to eq("binary content")
    end

    it "stores the relative_path from the parallel relative_paths[] array" do
      do_post
      doc = SourceDocument.find_by(filename: "good.txt")
      expect(doc.relative_path).to eq("subdir/good.txt")
    end

    it "computes content_hash as SHA-256 hex of the .md body" do
      do_post
      doc = SourceDocument.find_by(filename: "good.md")
      expect(doc.content_hash).to eq(Digest::SHA256.hexdigest(md_body))
    end

    it "stamps tenant_id from current_tenant on every written row" do
      do_post
      tenant_ids = SourceDocument.where(project_id: project_id).pluck(:tenant_id).uniq
      expect(tenant_ids).to eq([ BrainStub::DEFAULT_TENANT_ID ])
    end

    it "stamps project_id from the URL on every written row" do
      do_post
      project_ids = SourceDocument.where(tenant_id: BrainStub::DEFAULT_TENANT_ID).pluck(:project_id).uniq
      expect(project_ids).to eq([ project_id ])
    end
  end
  # rubocop:enable RSpec/MultipleMemoizedHelpers

  # ---------------------------------------------------------------------------
  # upload_batch_id semantics
  # ---------------------------------------------------------------------------
  describe "upload_batch_id" do
    it "stamps the same upload_batch_id on every row from a single POST" do
      post "/projects/#{project_id}/notes/upload",
           params: {
             notes: [
               upload_file(filename: "a.md", content: "alpha", content_type: "text/markdown"),
               upload_file(filename: "b.md", content: "beta",  content_type: "text/markdown"),
               upload_file(filename: "c.png", content: "PNG",  content_type: "image/png")
             ],
             relative_paths: [ "a.md", "b.md", "c.png" ]
           }
      batch_ids = SourceDocument.where(project_id: project_id).pluck(:upload_batch_id).uniq
      expect(batch_ids.length).to eq(1)
      expect(batch_ids.first).to be_a(String).and(match(/\A[0-9a-f-]{36}\z/i))
    end

    it "uses a different upload_batch_id for a second POST" do
      post "/projects/#{project_id}/notes/upload",
           params: { notes: [ upload_file(filename: "x.md", content: "x", content_type: "text/markdown") ],
                     relative_paths: [ "x.md" ] }
      first_batch = SourceDocument.where(project_id: project_id).pluck(:upload_batch_id).uniq.first

      post "/projects/#{project_id}/notes/upload",
           params: { notes: [ upload_file(filename: "y.md", content: "y", content_type: "text/markdown") ],
                     relative_paths: [ "y.md" ] }
      all_batches = SourceDocument.where(project_id: project_id).pluck(:upload_batch_id).uniq

      expect(all_batches.length).to eq(2)
      expect(all_batches).to include(first_batch)
    end
  end

  # ---------------------------------------------------------------------------
  # YAML frontmatter lift
  # ---------------------------------------------------------------------------
  describe "YAML frontmatter lift" do
    let(:fm_body) do
      "---\ntitle: Foo\naliases: [Bar]\ntype: ce:ConceptNote\n---\nbody text here\n"
    end
    let(:doc) { SourceDocument.find_by(filename: "frontmatter.md") }

    before do
      post "/projects/#{project_id}/notes/upload",
           params: {
             notes: [ upload_file(filename: "frontmatter.md", content: fm_body, content_type: "text/markdown") ],
             relative_paths: [ "frontmatter.md" ]
           }
    end


    it "parses the title key into yaml_frontmatter" do
      expect(doc.yaml_frontmatter["title"]).to eq("Foo")
    end

    it "parses the aliases key into yaml_frontmatter as an array" do
      expect(doc.yaml_frontmatter["aliases"]).to eq([ "Bar" ])
    end

    it "parses the type key into yaml_frontmatter" do
      expect(doc.yaml_frontmatter["type"]).to eq("ce:ConceptNote")
    end
  end

  # ---------------------------------------------------------------------------
  # Dedup by content_hash
  # ---------------------------------------------------------------------------
  describe "duplicate content_hash" do
    let(:body) { "duplicate body content\n" }
    let(:body_hash) { Digest::SHA256.hexdigest(body) }

    # Pre-existing row whose content_hash is what the controller's dedup
    # query will find. Not referenced by name in any example — the dedup
    # path is observed via skip_reason on the new row — so use `before`
    # rather than `let!` to satisfy RSpec/LetSetup.
    before do
      create(:source_document,
             project_id:    project_id,
             tenant_id:     BrainStub::DEFAULT_TENANT_ID,
             filename:      "original.md",
             relative_path: "original.md",
             mime_type:     "text/markdown",
             byte_size:     body.bytesize,
             content_hash:  body_hash,
             status:        "completed")
    end

    it "writes a new source_document row for the duplicate (does not reuse existing)" do
      expect {
        post "/projects/#{project_id}/notes/upload",
             params: { notes: [ upload_file(filename: "dup.md", content: body, content_type: "text/markdown") ],
                       relative_paths: [ "dup.md" ] }
      }.to change(SourceDocument, :count).by(1)
    end

    it "marks the new dup row with status 'skipped'" do
      post "/projects/#{project_id}/notes/upload",
           params: { notes: [ upload_file(filename: "dup.md", content: body, content_type: "text/markdown") ],
                     relative_paths: [ "dup.md" ] }
      dup = SourceDocument.find_by(filename: "dup.md")
      expect(dup.status).to eq("skipped")
    end

    it "marks the new dup row with skip_reason 'duplicate content_hash'" do
      post "/projects/#{project_id}/notes/upload",
           params: { notes: [ upload_file(filename: "dup.md", content: body, content_type: "text/markdown") ],
                     relative_paths: [ "dup.md" ] }
      dup = SourceDocument.find_by(filename: "dup.md")
      expect(dup.skip_reason).to eq("duplicate content_hash")
    end

    it "does NOT enqueue SourceDocumentExtractionJob for the dup row" do
      expect {
        post "/projects/#{project_id}/notes/upload",
             params: { notes: [ upload_file(filename: "dup.md", content: body, content_type: "text/markdown") ],
                       relative_paths: [ "dup.md" ] }
      }.not_to have_enqueued_job(SourceDocumentExtractionJob)
    end
  end

  # ---------------------------------------------------------------------------
  # Job enqueue semantics
  # ---------------------------------------------------------------------------
  describe "job enqueue" do
    it "enqueues SourceDocumentExtractionJob once per non-skipped row" do
      expect {
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes: [
                 upload_file(filename: "ok1.md",  content: "alpha", content_type: "text/markdown"),
                 upload_file(filename: "ok2.md",  content: "beta",  content_type: "text/markdown"),
                 upload_file(filename: "skip.png", content: "PNG",  content_type: "image/png")
               ],
               relative_paths: [ "ok1.md", "ok2.md", "skip.png" ]
             }
      }.to have_enqueued_job(SourceDocumentExtractionJob).exactly(2).times
    end

    it "enqueues with the source_document id as the argument" do
      post "/projects/#{project_id}/notes/upload",
           params: { notes: [ upload_file(filename: "only.md", content: "x", content_type: "text/markdown") ],
                     relative_paths: [ "only.md" ] }
      doc = SourceDocument.find_by(filename: "only.md")
      # Controller now enqueues with (id, tenant_id:) so the job
      # has the GUC seed available without a pre-find.
      expect(SourceDocumentExtractionJob).to have_been_enqueued.with(doc.id, tenant_id: doc.tenant_id)
    end

    it "does NOT enqueue any job when every uploaded file is skipped" do
      expect {
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes: [
                 upload_file(filename: "img.png",     content: "PNG",            content_type: "image/png"),
                 upload_file(filename: ".DS_Store",   content: "Bud1\x00",       content_type: "application/octet-stream")
               ],
               relative_paths: [ "img.png", ".DS_Store" ]
             }
      }.not_to have_enqueued_job(SourceDocumentExtractionJob)
    end
  end

  # ---------------------------------------------------------------------------
  # Redirect contract
  # ---------------------------------------------------------------------------
  describe "redirect after upload" do
    it "redirects to project_path(project, batch: <upload_batch_id>) with status 303" do
      post "/projects/#{project_id}/notes/upload",
           params: { notes: [ upload_file(filename: "x.md", content: "x", content_type: "text/markdown") ],
                     relative_paths: [ "x.md" ] }
      batch_id = SourceDocument.find_by(filename: "x.md").upload_batch_id
      expect(response).to redirect_to("/projects/#{project_id}?batch=#{batch_id}")
      expect(response).to have_http_status(:see_other)
    end
  end

  # ---------------------------------------------------------------------------
  # relative_paths[] length mismatch
  # ---------------------------------------------------------------------------
  # When fewer relative_paths entries are supplied than notes files, the
  # controller falls back to uploaded.original_filename for out-of-bounds
  # indices (`relative_paths[idx].presence || uploaded.original_filename`).
  # This pins the fallback so a future refactor can't silently break it.
  describe "relative_paths[] shorter than notes[] — fallback to original_filename" do
    let(:file_one) { upload_file(filename: "first.md",  content: "first body",  content_type: "text/markdown") }
    let(:file_two) { upload_file(filename: "second.md", content: "second body", content_type: "text/markdown") }

    before do
      post "/projects/#{project_id}/notes/upload",
           params: {
             notes:          [ file_one, file_two ],
             relative_paths: [ "provided/first.md" ]   # only 1 path for 2 files
           }
    end

    it "succeeds (redirects with 303)" do
      expect(response).to have_http_status(:see_other)
    end

    it "stores the provided relative_path for the first file" do
      doc = SourceDocument.find_by(filename: "first.md")
      expect(doc.relative_path).to eq("provided/first.md")
    end

    it "falls back to original_filename for the second file (out-of-bounds index)" do
      doc = SourceDocument.find_by(filename: "second.md")
      expect(doc.relative_path).to eq("second.md")
    end
  end

  # ---------------------------------------------------------------------------
  # coverage hardening
  # ---------------------------------------------------------------------------
  describe "coverage hardening" do
    # Gap 1: skipped rows must NOT have an ActiveStorage blob attached.
    # The controller only calls attach_file when skip_reason.nil?. This spec
    # pins that branch so a future refactor can't silently attach blobs to
    # skipped rows (e.g. extension-not-allowed).
    describe "gap 1 — skipped rows have no ActiveStorage attachment" do
      it "does not attach a file blob when the file is extension-not-allowed" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "image.png", content: "\x89PNG\r\n\x1a\n" + ("a" * 100), content_type: "image/png") ],
               relative_paths: [ "image.png" ]
             }
        doc = SourceDocument.find_by(filename: "image.png")
        expect(doc.file.attached?).to be(false)
        expect(ActiveStorage::Attachment.where(record: doc).count).to eq(0)
      end
    end

    # Gap 2: intra-batch duplicates — two files with the same SHA-256 in one POST.
    # Fixed: seen_hashes Set tracks hashes within the loop before any DB commit,
    # so the second identical file is caught by the intra-batch check rather than
    # slipping through the DB exists? query (which can't see uncommitted rows).
    # The fix is a 3-line change in the controller (seen_hashes Set) — preferred
    # over documenting the limitation because the change is minimal and correct.
    describe "gap 2 — intra-batch duplicate SHA-256" do
      let(:shared_body) { "identical content for both files\n" }

      it "writes two source_document rows (one per file)" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:          [
                   upload_file(filename: "first.md",  content: shared_body, content_type: "text/markdown"),
                   upload_file(filename: "second.md", content: shared_body, content_type: "text/markdown")
                 ],
                 relative_paths: [ "first.md", "second.md" ]
               }
        }.to change(SourceDocument, :count).by(2)
      end

      it "saves the first file as pending (no skip_reason)" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:          [
                 upload_file(filename: "first.md",  content: shared_body, content_type: "text/markdown"),
                 upload_file(filename: "second.md", content: shared_body, content_type: "text/markdown")
               ],
               relative_paths: [ "first.md", "second.md" ]
             }
        first = SourceDocument.find_by(filename: "first.md")
        expect(first.status).to eq("pending")
        expect(first.skip_reason).to be_nil
      end

      it "saves the second (duplicate) file as skipped with 'duplicate content_hash'" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:          [
                 upload_file(filename: "first.md",  content: shared_body, content_type: "text/markdown"),
                 upload_file(filename: "second.md", content: shared_body, content_type: "text/markdown")
               ],
               relative_paths: [ "first.md", "second.md" ]
             }
        second = SourceDocument.find_by(filename: "second.md")
        expect(second.status).to eq("skipped")
        expect(second.skip_reason).to eq("duplicate content_hash")
      end
    end

    # Gap 3: mime_type is always detected (via Marcel) regardless of skip status.
    # The controller calls detect_mime_type before determine_skip_reason, so even
    # extension-not-allowed rows get a real mime_type, not blank. This pins the
    # Marcel-vs-declared-content-type fallback path for .png uploads.
    describe "gap 3 — mime_type detected on skipped-extension rows" do
      it "stores the Marcel-detected mime_type on an extension-not-allowed row" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "image.png", content: "\x89PNG\r\n\x1a\n" + ("a" * 100), content_type: "image/png") ],
               relative_paths: [ "image.png" ]
             }
        doc = SourceDocument.find_by(filename: "image.png")
        expect(doc.mime_type).to eq("image/png")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # critique hardening
  # ---------------------------------------------------------------------------
  describe "critique hardening" do
    # Item 1 — Authorization: upload to a project not found in Brain is rejected.
    describe "item 1 — Brain 404 on project rejects upload" do
      before { stub_brain_get_project_not_found(id: project_id) }

      it "redirects to projects_path" do
        post "/projects/#{project_id}/notes/upload",
             params: { notes: [ upload_file(filename: "a.md", content: "hello") ],
                       relative_paths: [ "a.md" ] }
        expect(response).to redirect_to(projects_path)
      end

      it "does not persist any source_document rows" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: { notes: [ upload_file(filename: "a.md", content: "hello") ],
                         relative_paths: [ "a.md" ] }
        }.not_to change(SourceDocument, :count)
      end
    end

    describe "item 1 — Brain unavailable on project lookup rejects upload" do
      before { stub_brain_get_project_unavailable(id: project_id) }

      it "redirects to projects_path (not 503)" do
        post "/projects/#{project_id}/notes/upload",
             params: { notes: [ upload_file(filename: "a.md", content: "hello") ],
                       relative_paths: [ "a.md" ] }
        expect(response).to redirect_to(projects_path)
      end

      it "does not persist any source_document rows" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: { notes: [ upload_file(filename: "a.md", content: "hello") ],
                         relative_paths: [ "a.md" ] }
        }.not_to change(SourceDocument, :count)
      end
    end

    # Item 2 — params[:notes] type guard: a plain String in the notes array
    # must be skipped without raising NoMethodError.
    describe "item 2 — non-file value in notes[] is silently skipped" do
      it "does not raise and persists no rows for a plain-string notes param" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: { "notes[]" => "not-a-file", relative_paths: [] }
        }.not_to change(SourceDocument, :count)
        expect(response).to have_http_status(:see_other)
      end
    end

    # Item 3 — MAX_FILES_PER_BATCH cap: files beyond the ceiling are truncated.
    # We temporarily lower the constant to a small value so the spec stays fast.
    describe "item 3 — MAX_FILES_PER_BATCH cap" do
      it "processes at most MAX_FILES_PER_BATCH files from the uploaded array" do
        stub_const("SourceDocumentsController::MAX_FILES_PER_BATCH", 3)
        files = 5.times.map { |i|
          upload_file(filename: "f#{i}.md", content: "body #{i}", content_type: "text/markdown")
        }
        paths = 5.times.map { |i| "f#{i}.md" }

        expect {
          post "/projects/#{project_id}/notes/upload",
               params: { notes: files, relative_paths: paths }
        }.to change(SourceDocument, :count).by(3)

        expect(flash[:alert]).to match(/Only the first \d+ files were processed/)
        expect(flash[:alert]).to match(/\d+ files were dropped/)
      end
    end

    # Item 5 — Frontmatter is NOT read for skipped (oversized) files.
    # The controller only calls parse_frontmatter when skip_reason is nil,
    # so a huge .md never has its contents slurped into RAM.
    describe "item 5 — frontmatter not parsed for skipped files" do
      it "stores nil yaml_frontmatter on a file-too-large row" do
        huge = "a" * (SourceDocument::MAX_BYTE_SIZE + 1)
        post "/projects/#{project_id}/notes/upload",
             params: { notes: [ upload_file(filename: "big.md", content: huge, content_type: "text/markdown") ],
                       relative_paths: [ "big.md" ] }
        doc = SourceDocument.find_by(filename: "big.md")
        expect(doc.yaml_frontmatter).to be_nil
      end
    end

    # Item 6 — Empty notes[] array: posting with no files redirects cleanly.
    # Array([]) produces an empty array → actual_files is empty → short-circuit.
    describe "item 6 — empty notes[] array" do
      it "redirects to the project path with no files uploaded notice" do
        post "/projects/#{project_id}/notes/upload",
             params: { notes: [], relative_paths: [] }
        expect(response).to redirect_to(project_path(project_id))
        expect(response).to have_http_status(:see_other)
      end

      it "does not persist any rows" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: { notes: [], relative_paths: [] }
        }.not_to change(SourceDocument, :count)
      end
    end

    # Item 7 — Save failure flash: when a row fails to save, flash[:alert]
    # reports the count and redirect still proceeds with the batch UUID.
    describe "item 7 — save failure produces flash alert" do
      it "sets flash[:alert] matching /could not be saved/ when a save fails" do
        # Simulate a model-level validation failure without touching the DB by
        # building a failing double and injecting it via SourceDocument.new stub.
        failing_doc = instance_double(SourceDocument,
          save: false,
          errors: instance_double(ActiveModel::Errors, full_messages: [ "Filename can't be blank" ]),
          content_hash: "fakehash",
          skip_reason: nil,
          status: "pending")
        real_new = SourceDocument.method(:new)
        first_call = true
        allow(SourceDocument).to receive(:new).and_wrap_original do |m, *args, **kwargs|
          if first_call
            first_call = false
            failing_doc
          else
            real_new.call(*args, **kwargs)
          end
        end

        post "/projects/#{project_id}/notes/upload",
             params: {
               notes: [
                 upload_file(filename: "ok.md",   content: "good",  content_type: "text/markdown"),
                 upload_file(filename: "ok2.md",  content: "also",  content_type: "text/markdown")
               ],
               relative_paths: [ "ok.md", "ok2.md" ]
             }

        expect(flash[:alert]).to match(/could not be saved/)
        expect(response).to have_http_status(:see_other)
      end
    end

    # Item 43 — parse_frontmatter StandardError rescue: a .md file with
    # malformed YAML frontmatter (e.g. tab-indented key) must produce an
    # empty yaml_frontmatter hash rather than raising, and the row must save.
    describe "item 43 — malformed YAML frontmatter is rescued to {}" do
      let(:malformed_path) { Rails.root.join("spec/fixtures/files/uploads/malformed_frontmatter.md") }

      it "saves the row with yaml_frontmatter as {}" do
        file = Rack::Test::UploadedFile.new(malformed_path, "text/markdown", true,
                                            original_filename: "malformed_frontmatter.md")
        post "/projects/#{project_id}/notes/upload",
             params: { notes: [ file ], relative_paths: [ "malformed_frontmatter.md" ] }
        doc = SourceDocument.find_by(filename: "malformed_frontmatter.md")
        expect(doc).to be_present
        expect(doc.yaml_frontmatter).to eq({})
      end

      it "saves the row successfully (does not count as a save failure)" do
        file = Rack::Test::UploadedFile.new(malformed_path, "text/markdown", true,
                                            original_filename: "malformed_frontmatter.md")
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: { notes: [ file ], relative_paths: [ "malformed_frontmatter.md" ] }
        }.to change(SourceDocument, :count).by(1)
        expect(flash[:alert]).not_to match(/could not be saved/)
      end
    end

    # Item 8 — Hash-shaped notes param ({"0" => file}) is rejected with a
    # clear error rather than silently doing nothing.
    describe "item 8 — hash-shaped notes param" do
      it "redirects with Invalid upload payload alert" do
        # Rails test helpers don't pass hash-shaped multipart natively, but
        # we can post with the raw key to simulate a non-array param.
        post "/projects/#{project_id}/notes/upload",
             params: { "notes" => { "0" => upload_file(filename: "x.md", content: "x") },
                       relative_paths: [] }
        expect(response).to have_http_status(:see_other)
        expect(flash[:alert]).to match(/Invalid upload payload/)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Per-file rescue paths
  # ---------------------------------------------------------------------------
  describe "per-file rescue paths" do
    # RecordNotUnique with a non-nil content_hash → retry as tombstone row.
    # The controller retries with content_hash: nil and skip_reason set, so the
    # batch still produces a record (build_and_persist returns nil, not false).
    describe "RecordNotUnique with content_hash present → tombstone retry" do
      it "continues processing the rest of the batch after a RecordNotUnique race" do
        # Allow the first SourceDocument#save to raise RecordNotUnique, the retry
        # save (with content_hash: nil) to succeed, and subsequent files to succeed
        # normally. We do this by tracking the call count on the instance doubles.
        call_count = 0
        real_new = SourceDocument.method(:new)
        allow(SourceDocument).to receive(:new).and_wrap_original do |_m, *args, **kwargs|
          instance = real_new.call(*args, **kwargs)
          call_count += 1
          if call_count == 1
            save_count = 0
            allow(instance).to receive(:save).and_wrap_original do |m|
              save_count += 1
              if save_count == 1
                raise ActiveRecord::RecordNotUnique
              else
                m.call
              end
            end
          end
          instance
        end

        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes: [
                   upload_file(filename: "race.md",  content: "collision content", content_type: "text/markdown"),
                   upload_file(filename: "clean.md", content: "clean content",     content_type: "text/markdown")
                 ],
                 relative_paths: [ "race.md", "clean.md" ]
               }
        }.to change(SourceDocument, :count).by(2)

        expect(SourceDocument.find_by(filename: "race.md").skip_reason).to eq("duplicate content_hash")
        expect(SourceDocument.find_by(filename: "clean.md").status).to eq("pending")
        expect(response).to have_http_status(:see_other)
      end
    end

    # RecordNotUnique with content_hash present → tombstone retry fails → save_failures incremented.
    # Stubs: first save raises RecordNotUnique; tombstone retry save returns false (inner validation
    # reject). Asserts the flash[:alert] mentions "could not be saved" so the user is notified.
    describe "RecordNotUnique tombstone retry save fails → flash alert" do
      it "sets flash[:alert] matching /could not be saved/ when tombstone retry save fails" do
        real_new = SourceDocument.method(:new)
        first_call = true
        allow(SourceDocument).to receive(:new).and_wrap_original do |_m, *args, **kwargs|
          instance = real_new.call(*args, **kwargs)
          if first_call
            first_call = false
            save_count = 0
            allow(instance).to receive(:save).and_wrap_original do |m|
              save_count += 1
              if save_count == 1
                raise ActiveRecord::RecordNotUnique
              else
                false
              end
            end
            allow(instance).to receive(:errors).and_return(
              instance_double(ActiveModel::Errors, full_messages: [ "relative_path is invalid" ])
            )
          end
          instance
        end

        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "race.md", content: "collision", content_type: "text/markdown") ],
               relative_paths: [ "race.md" ]
             }

        expect(flash[:alert]).to match(/could not be saved/)
        expect(response).to have_http_status(:see_other)
      end
    end

    # Errno::EIO → caught by the per-file rescue, batch continues.
    describe "Errno::EIO on tempfile read → file skipped, batch continues" do
      it "persists the remaining files and redirects after an EIO on one file" do
        # Stub pre_hash_skip_reason to raise EIO on the first file's tempfile
        # by intercepting the SourceDocument.binary_content? call after the
        # tempfile rewind (binary sniff is the last pre-hash check).
        first_call = true
        allow(SourceDocument).to receive(:binary_content?).and_wrap_original do |m, io|
          if first_call
            first_call = false
            raise Errno::EIO, "Input/output error — simulated disk fault"
          else
            m.call(io)
          end
        end

        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes: [
                   upload_file(filename: "bad.md",  content: "eio content",  content_type: "text/markdown"),
                   upload_file(filename: "good.md", content: "safe content", content_type: "text/markdown")
                 ],
                 relative_paths: [ "bad.md", "good.md" ]
               }
        }.to change(SourceDocument, :count).by(1)

        good_doc = SourceDocument.find_by(filename: "good.md")
        expect(good_doc).to be_present
        expect(good_doc.status).to eq("pending")
        expect(response).to have_http_status(:see_other)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # client_batch_id idempotency guard
  # ---------------------------------------------------------------------------
  describe "client_batch_id idempotency" do
    let(:known_batch_id)   { SecureRandom.uuid }
    let(:known_upload_batch_id) { SecureRandom.uuid }

    # Replay detection: when (tenant_id, project_id, client_batch_id) already
    # exists, the POST short-circuits to the original batch's results page
    # without creating a new row.
    describe "replay short-circuits to original batch" do
      before do
        # tenant_id: BrainStub::DEFAULT_TENANT_ID is intentional fixture isolation.
        # current_tenant_id is sourced from current_account.tenant (see ADR-005).
        # Without this explicit override a factory default tenant_id would silently
        # mismatch the controller's WHERE clause, causing replay detection to miss
        # the row and the short-circuit to fail.
        create(:source_document,
               project_id:      project_id,
               tenant_id:       BrainStub::DEFAULT_TENANT_ID,
               client_batch_id: known_batch_id,
               upload_batch_id: known_upload_batch_id,
               filename:        "original.md",
               relative_path:   "original.md",
               mime_type:       "text/markdown",
               byte_size:       5,
               content_hash:    Digest::SHA256.hexdigest("hello"),
               status:          "completed")
      end

      it "redirects to the original batch results page" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "replay.md", content: "new content", content_type: "text/markdown") ],
               relative_paths:  [ "replay.md" ],
               client_batch_id: known_batch_id
             }
        expect(response).to redirect_to("/projects/#{project_id}?batch=#{known_upload_batch_id}")
        expect(response).to have_http_status(:see_other)
      end

      it "does not create a new SourceDocument row on replay" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:           [ upload_file(filename: "replay.md", content: "new content", content_type: "text/markdown") ],
                 relative_paths:  [ "replay.md" ],
                 client_batch_id: known_batch_id
               }
        }.not_to change(SourceDocument, :count)
      end

      it "sets a notice flash (not alert) on replay" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "replay.md", content: "new content", content_type: "text/markdown") ],
               relative_paths:  [ "replay.md" ],
               client_batch_id: known_batch_id
             }
        expect(flash[:notice]).to match(/already received/i)
        expect(flash[:alert]).to be_nil
      end
    end

    # Replay detection applies regardless of the prior row's status. The WHERE
    # clause matches on (tenant_id, project_id, client_batch_id) only; status is
    # NOT in the filter. The realistic double-submit scenario is a POST arriving
    # before extraction completes, so the existing row is "pending".
    describe "replay short-circuits when prior row status is 'pending' (pre-extraction double-submit)" do
      let(:a2_batch_id)        { SecureRandom.uuid }
      let(:a2_upload_batch_id) { SecureRandom.uuid }

      before do
        # tenant_id: BrainStub::DEFAULT_TENANT_ID — same fixture-isolation rationale
        # as Spec A. The prior row's status is "pending" to represent the realistic
        # double-submit scenario where extraction has not yet run.
        create(:source_document,
               project_id:      project_id,
               tenant_id:       BrainStub::DEFAULT_TENANT_ID,
               client_batch_id: a2_batch_id,
               upload_batch_id: a2_upload_batch_id,
               filename:        "pending_original.md",
               relative_path:   "pending_original.md",
               mime_type:       "text/markdown",
               byte_size:       5,
               content_hash:    Digest::SHA256.hexdigest("pending hello"),
               status:          "pending")
      end

      it "redirects to the original batch when prior row's status is 'pending'" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "a2_replay.md", content: "new content", content_type: "text/markdown") ],
               relative_paths:  [ "a2_replay.md" ],
               client_batch_id: a2_batch_id
             }
        expect(response).to redirect_to("/projects/#{project_id}?batch=#{a2_upload_batch_id}")
        expect(response).to have_http_status(:see_other)
      end

      it "does not create a new row when replaying against a pending row" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:           [ upload_file(filename: "a2_replay.md", content: "new content", content_type: "text/markdown") ],
                 relative_paths:  [ "a2_replay.md" ],
                 client_batch_id: a2_batch_id
               }
        }.not_to change(SourceDocument, :count)
      end

      it "sets flash[:notice] matching /already received/i when replaying against a pending row" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "a2_replay.md", content: "new content", content_type: "text/markdown") ],
               relative_paths:  [ "a2_replay.md" ],
               client_batch_id: a2_batch_id
             }
        expect(flash[:notice]).to match(/already received/i)
        expect(flash[:alert]).to be_nil
      end
    end

    # Two distinct client_batch_ids both succeed — each persists its own rows.
    describe "distinct client_batch_ids produce separate rows" do
      it "creates two rows when two distinct client_batch_ids are used" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:           [ upload_file(filename: "b1.md", content: "batch one", content_type: "text/markdown") ],
                 relative_paths:  [ "b1.md" ],
                 client_batch_id: SecureRandom.uuid
               }
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:           [ upload_file(filename: "b2.md", content: "batch two", content_type: "text/markdown") ],
                 relative_paths:  [ "b2.md" ],
                 client_batch_id: SecureRandom.uuid
               }
        }.to change(SourceDocument, :count).by(2)
      end

      it "persists the client_batch_id on each created row" do
        cbid = SecureRandom.uuid
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "cbid.md", content: "cbid test", content_type: "text/markdown") ],
               relative_paths:  [ "cbid.md" ],
               client_batch_id: cbid
             }
        doc = SourceDocument.find_by(filename: "cbid.md")
        expect(doc.client_batch_id).to eq(cbid)
      end
    end

    # Absent client_batch_id falls back to existing behaviour (no-op replay guard).
    describe "missing client_batch_id falls back to normal upload flow" do
      it "succeeds and creates a row when client_batch_id is omitted" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:          [ upload_file(filename: "no_cbid.md", content: "no cbid", content_type: "text/markdown") ],
                 relative_paths: [ "no_cbid.md" ]
               }
        }.to change(SourceDocument, :count).by(1)
        expect(response).to have_http_status(:see_other)
      end

      it "leaves client_batch_id nil when omitted" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "no_cbid.md", content: "no cbid", content_type: "text/markdown") ],
               relative_paths: [ "no_cbid.md" ]
             }
        doc = SourceDocument.find_by(filename: "no_cbid.md")
        expect(doc.client_batch_id).to be_nil
      end
    end

    # Malformed client_batch_id (non-UUID string) is treated as absent — no 500.
    describe "malformed client_batch_id is treated as absent" do
      it "succeeds and creates a row when client_batch_id is garbage" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:           [ upload_file(filename: "garbage.md", content: "garbage cbid", content_type: "text/markdown") ],
                 relative_paths:  [ "garbage.md" ],
                 client_batch_id: "not-a-uuid"
               }
        }.to change(SourceDocument, :count).by(1)
        expect(response).to have_http_status(:see_other)
      end

      it "leaves client_batch_id nil when param is malformed" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "garbage.md", content: "garbage cbid", content_type: "text/markdown") ],
               relative_paths:  [ "garbage.md" ],
               client_batch_id: "not-a-uuid"
             }
        doc = SourceDocument.find_by(filename: "garbage.md")
        expect(doc.client_batch_id).to be_nil
      end
    end

    # Replay redirect preserves ?batch= param AND sets flash[:notice].
    # The replay redirect target is project_path(project_id, batch: existing.upload_batch_id).
    # When the original batch contained skipped files, the project show page renders
    # the skipped-files banner via ?batch=. This spec pins the redirect contract at
    # the request level: the second POST must redirect to the original ?batch= URL
    # AND set flash[:notice] = "Upload already received." — both signals together.
    # System-level banner rendering is covered by existing folder_upload_spec.rb specs.
    describe "replay redirect preserves ?batch= param and sets flash[:notice]" do
      let(:a3_batch_id)        { SecureRandom.uuid }
      let(:a3_upload_batch_id) { SecureRandom.uuid }

      before do
        # First POST: mixed batch — 1 valid .md + 1 .png (skipped: extension not allowed).
        # We simulate the post-first-POST DB state directly via factory rather than
        # driving a real first POST, because the system spec approach is fragile for
        # request-level assertions. The skipped .png row shares a3_upload_batch_id.
        # tenant_id: BrainStub::DEFAULT_TENANT_ID — same fixture-isolation rationale
        # as Spec A: must match the controller's current_tenant resolution.
        create(:source_document,
               project_id:      project_id,
               tenant_id:       BrainStub::DEFAULT_TENANT_ID,
               client_batch_id: a3_batch_id,
               upload_batch_id: a3_upload_batch_id,
               filename:        "valid_doc.md",
               relative_path:   "valid_doc.md",
               mime_type:       "text/markdown",
               byte_size:       10,
               content_hash:    Digest::SHA256.hexdigest("valid doc content"),
               status:          "completed")

        create(:source_document,
               project_id:      project_id,
               tenant_id:       BrainStub::DEFAULT_TENANT_ID,
               client_batch_id: a3_batch_id,
               upload_batch_id: a3_upload_batch_id,
               filename:        "skipped.png",
               relative_path:   "skipped.png",
               mime_type:       "image/png",
               byte_size:       50,
               content_hash:    nil,
               status:          "skipped",
               skip_reason:     "extension not allowed")
      end

      it "redirects the second POST to the original ?batch= URL" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "a3_replay.md", content: "replay content", content_type: "text/markdown") ],
               relative_paths:  [ "a3_replay.md" ],
               client_batch_id: a3_batch_id
             }
        expect(response).to redirect_to("/projects/#{project_id}?batch=#{a3_upload_batch_id}")
        expect(response).to have_http_status(:see_other)
      end

      it "sets flash[:notice] matching /already received/i on the replay" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "a3_replay.md", content: "replay content", content_type: "text/markdown") ],
               relative_paths:  [ "a3_replay.md" ],
               client_batch_id: a3_batch_id
             }
        expect(flash[:notice]).to match(/already received/i)
        expect(flash[:alert]).to be_nil
      end

      it "does not create additional rows on the replay" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:           [ upload_file(filename: "a3_replay.md", content: "replay content", content_type: "text/markdown") ],
                 relative_paths:  [ "a3_replay.md" ],
                 client_batch_id: a3_batch_id
               }
        }.not_to change(SourceDocument, :count)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # binary_content? rewind ordering
  #
  # binary_content? runs after frontmatter parse and SHA-256 hash, both of
  # which rewind their tempfiles in ensure blocks. Confirm a file containing
  # NUL bytes is still classified as binary even after those prior reads.
  # ---------------------------------------------------------------------------
  describe "binary_content? rewind ordering" do
    it "classifies a file with NUL bytes as skipped/binary even after prior tempfile reads" do
      # 1024 bytes of "a" then a NUL: guaranteed to trip the binary sniff
      # regardless of whether prior reads have advanced the file cursor.
      binary_content = ("a" * 1_023) + "\x00"
      post "/projects/#{project_id}/notes/upload",
           params: {
             notes:          [ upload_file(filename: "nulls.md", content: binary_content, content_type: "text/markdown") ],
             relative_paths: [ "nulls.md" ]
           }

      doc = SourceDocument.find_by(filename: "nulls.md")
      expect(doc).to be_present
      expect(doc.status).to eq("skipped")
      expect(doc.skip_reason).to eq("binary content")
    end
  end

  # ---------------------------------------------------------------------------
  # replay-detection hardening
  # ---------------------------------------------------------------------------

  # Cross-tenant + cross-project isolation
  #
  # Defense-in-depth: the replay lookup must scope by tenant_id so that
  # a pre-existing row belonging to a different tenant (or a different
  # project in the same tenant) does NOT trigger a replay redirect for
  # the current request.
  #
  # Cross-project case (same tenant): if the existing row lives under
  # project_id_A and the POST targets project_id_B with the same cbid,
  # the lookup must NOT return the project_A row — the WHERE project_id:
  # clause already handles this, so this sub-case verifies the existing
  # query is correct.
  #
  # Cross-tenant case: a row exists with (project_id, tenant_A, cbid).
  # When tenant_B POSTs to the same project with the same cbid, the
  # current lookup (no tenant_id column) would find tenant_A's row and
  # redirect to tenant_A's upload_batch. With tenant_id added to the
  # WHERE, tenant_B's lookup finds nothing and proceeds to save a fresh
  # row.
  describe "cross-tenant and cross-project replay isolation" do
    let(:cbid_e)       { SecureRandom.uuid }
    let(:ub_a)         { SecureRandom.uuid }
    let(:project_id_a) { project_id }
    let(:project_id_b) { "bbb00000-0000-0000-0000-000000000002" }

    # ---------------------------------------------------------------------------
    # Sub-case 1: cross-project (same tenant).
    # Pre-create a row for (project_id_A, DEFAULT_TENANT, cbid_e, ub_a).
    # POST to project_id_B with the same cbid_e → expect a NEW row for project B,
    # NOT a redirect to ub_a.
    # ---------------------------------------------------------------------------
    describe "cross-project: same tenant, different project" do
      before do
        stub_brain_get_project(id: project_id_b,
                               returning: { "id" => project_id_b, "name" => "Project B", "description" => "" })
        create(:source_document,
               project_id:      project_id_a,
               tenant_id:       BrainStub::DEFAULT_TENANT_ID,
               client_batch_id: cbid_e,
               upload_batch_id: ub_a,
               filename:        "cross_proj_original.md",
               relative_path:   "cross_proj_original.md",
               mime_type:       "text/markdown",
               byte_size:       7,
               content_hash:    Digest::SHA256.hexdigest("proj_a_content"),
               status:          "completed")
      end

      it "creates a new row when project_id differs (not a replay)" do
        expect {
          post "/projects/#{project_id_b}/notes/upload",
               params: {
                 notes:           [ upload_file(filename: "cross_proj_new.md", content: "proj b content", content_type: "text/markdown") ],
                 relative_paths:  [ "cross_proj_new.md" ],
                 client_batch_id: cbid_e
               }
        }.to change(SourceDocument, :count).by(1)
      end

      it "does NOT redirect to the project-A batch on a cross-project POST" do
        post "/projects/#{project_id_b}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "cross_proj_new.md", content: "proj b content", content_type: "text/markdown") ],
               relative_paths:  [ "cross_proj_new.md" ],
               client_batch_id: cbid_e
             }
        expect(response).not_to redirect_to("/projects/#{project_id_b}?batch=#{ub_a}")
      end
    end

    # ---------------------------------------------------------------------------
    # Sub-case 2: cross-tenant (different tenant, same project).
    # Pre-create a row for (project_id_A, TENANT_A, cbid_e, ub_a).
    # Update the signed-in operator's tenant_id to tenant_b and POST to the same
    # project with the same cbid_e. The controller resolves current_tenant_id =
    # TENANT_B_ID. With tenant_id in the WHERE, the lookup finds nothing → fresh row.
    # Without tenant_id in the WHERE, the lookup finds TENANT_A's row and
    # erroneously redirects to ub_a.
    # ---------------------------------------------------------------------------
    describe "cross-tenant: same project, different tenant" do
      let(:tenant_b_id)   { "aaaabbbb-0000-0000-0000-000000000099" }
      let(:tenant_b_slug) { "tenant-b-e2e" }

      before do
        # Ensure tenant_b exists in the DB so current_tenant doesn't raise.
        Tenant.find_or_create_by!(slug: tenant_b_slug) do |t|
          t.id   = tenant_b_id
          t.name = "Tenant B"
        end

        # Stub Brain for tenant_b's header (different X-Finch-Tenant value).
        secret = ENV.fetch("BIRD_BRAIN_SHARED_SECRET", "test-secret")
        addr   = ENV.fetch("FINCH_BRAIN_ADDR", "127.0.0.1:8080")
        WebMock.stub_request(:get, "http://#{addr}/v1/projects/#{project_id_a}")
               .with(headers: { "Authorization" => "Bearer #{secret}",
                                "X-Finch-Tenant" => tenant_b_id })
               .to_return(status: 200,
                          body: { "tenant_id" => tenant_b_id,
                                  "id"        => project_id_a, "name" => "Upload Project",
                                  "description" => "", "created_at" => Time.current.iso8601,
                                  "updated_at"  => Time.current.iso8601 }.to_json,
                          headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => tenant_b_id })
        WebMock.stub_request(:get, "http://#{addr}/v1/projects/#{project_id_a}/notes")
               .with(headers: { "Authorization" => "Bearer #{secret}",
                                "X-Finch-Tenant" => tenant_b_id })
               .to_return(status: 200,
                          body: { "notes" => [] }.to_json,
                          headers: { "Content-Type" => "application/json", "X-Finch-Resolved-Tenant" => tenant_b_id })

        # The existing row belongs to TENANT_A (DEFAULT_TENANT_ID).
        create(:source_document,
               project_id:      project_id_a,
               tenant_id:       BrainStub::DEFAULT_TENANT_ID,
               client_batch_id: cbid_e,
               upload_batch_id: ub_a,
               filename:        "cross_tenant_original.md",
               relative_path:   "cross_tenant_original.md",
               mime_type:       "text/markdown",
               byte_size:       7,
               content_hash:    Digest::SHA256.hexdigest("tenant_a_content"),
               status:          "completed")

        ActsAsTenant.without_tenant do
          operator = Account.find_by!(email: AuthHelpers::DEFAULT_EMAIL)
          operator.update_columns(tenant_id: tenant_b_id)
        end
      end

      # ADR-005: current_tenant is sourced from current_account.tenant, not ENV.
      # Re-stamp the signed-in operator's tenant_id mid-test to simulate
      # tenant_b making the request. Runs after the top-level `before { sign_in }`
      # so the operator row exists.

      it "creates a new row for tenant_b rather than replaying tenant_a's batch" do
        # `change(SourceDocument, :count)` measures pre/post under
        # whatever tenant GUC is active at each measurement, which differs
        # across the request boundary (factory pinned tenant_a → controller
        # switches to tenant_b). Use the cross-tenant raw count via
        # `unscoped` + WITHOUT tenant scoping (raw SQL bypasses ActsAsTenant
        # but RLS still applies, so issue under finch's tenant scope which
        # both rows are NOT under, then via SQL with the BYPASS-friendly
        # count(*) check). Simplest: assert filename presence + tenant scope.
        post "/projects/#{project_id_a}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "cross_tenant_new.md", content: "tenant b content", content_type: "text/markdown") ],
               relative_paths:  [ "cross_tenant_new.md" ],
               client_batch_id: cbid_e
             }
        # GUC is now tenant_b after the request — find the new row scoped by
        # tenant_b and assert it exists with the expected filename.
        new_row = SourceDocument.where(tenant_id: tenant_b_id, filename: "cross_tenant_new.md").first
        expect(new_row).not_to be_nil,
          "expected a new source_document for tenant_b under project_a; got nothing"
      end

      it "does NOT redirect tenant_b to tenant_a's upload batch" do
        post "/projects/#{project_id_a}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "cross_tenant_new.md", content: "tenant b content", content_type: "text/markdown") ],
               relative_paths:  [ "cross_tenant_new.md" ],
               client_batch_id: cbid_e
             }
        # Currently redirects to ub_a (tenant_a's batch) because no tenant scoping.
        expect(response).not_to redirect_to("/projects/#{project_id_a}?batch=#{ub_a}")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # F28: cross-tenant content_hash isolation
  #
  # The `existing_hashes` pre-fetch query in SourceDocumentsController#create
  # is scoped by project_id but NOT by tenant_id:
  #
  #     SourceDocument.live.where(project_id: project_id)
  #                        .where.not(content_hash: nil)
  #                        .pluck(:content_hash)
  #
  # In a multi-tenant deployment, tenant A's source_document with
  # content_hash = X under project P1 will match tenant B's upload of the
  # same content under tenant B's own project — the dedup query erroneously
  # finds tenant A's hash, marks tenant B's row as a duplicate, and skips
  # extraction. The fix is to add `tenant_id: tenant_id` to the WHERE clause
  # so dedup is scoped to (tenant_id, project_id, content_hash).
  #
  # Two specs pin the contract:
  #   - cross-tenant content_hash collision does NOT trigger a dedup skip
  #   - same-tenant content_hash collision STILL triggers a dedup skip
  # ---------------------------------------------------------------------------
  describe "cross-tenant content_hash isolation" do
    let(:shared_body)  { "shared content body across tenants\n" }
    let(:shared_hash)  { Digest::SHA256.hexdigest(shared_body) }

    # -------------------------------------------------------------------------
    # F28 vulnerability spec: tenant B's upload of content matching tenant A's
    # existing content_hash must NOT be deduped against tenant A's row.
    # -------------------------------------------------------------------------
    describe "cross-tenant: identical content_hash under different tenants" do
      let(:tenant_b_id)   { "ccccdddd-0000-0000-0000-0000000000f2" }
      let(:tenant_b_slug) { "tenant-b-f28" }
      # Same project_id is used by both tenants. In a real deployment, project
      # IDs are unique per tenant in Brain — but the dedup query in Bird is
      # not tenant-scoped, so even if project IDs collided across tenants
      # (or the same project_id were re-used in tests/fixtures), tenant B's
      # uploads must remain isolated from tenant A's content_hashes.
      let(:shared_project_id) { project_id }

      before do
        # Tenant B must exist in the DB so current_tenant resolution succeeds.
        Tenant.find_or_create_by!(slug: tenant_b_slug) do |t|
          t.id   = tenant_b_id
          t.name = "Tenant B"
        end

        # Stub the Brain project lookup for tenant B's tenant header.
        secret = ENV.fetch("BIRD_BRAIN_SHARED_SECRET", "test-secret")
        addr   = ENV.fetch("FINCH_BRAIN_ADDR", "127.0.0.1:8080")
        WebMock.stub_request(:get, "http://#{addr}/v1/projects/#{shared_project_id}")
               .with(headers: { "Authorization" => "Bearer #{secret}",
                                "X-Finch-Tenant" => tenant_b_id })
               .to_return(status: 200,
                          body: { "id" => shared_project_id, "name" => "Upload Project",
                                  "description" => "", "tenant_id" => tenant_b_id,
                                  "created_at" => Time.current.iso8601,
                                  "updated_at"  => Time.current.iso8601 }.to_json,
                          headers: { "Content-Type" => "application/json",
                                     "X-Finch-Resolved-Tenant" => tenant_b_id })
        WebMock.stub_request(:get, "http://#{addr}/v1/projects/#{shared_project_id}/notes")
               .with(headers: { "Authorization" => "Bearer #{secret}",
                                "X-Finch-Tenant" => tenant_b_id })
               .to_return(status: 200,
                          body: { "notes" => [] }.to_json,
                          headers: { "Content-Type" => "application/json",
                                     "X-Finch-Resolved-Tenant" => tenant_b_id })

        # Tenant A's pre-existing row carries the shared content_hash. The
        # vulnerability: this row is the "match" that the unscoped existing_hashes
        # query returns when tenant B uploads the same content.
        create(:source_document,
               project_id:    shared_project_id,
               tenant_id:     BrainStub::DEFAULT_TENANT_ID,
               filename:      "tenant_a_original.md",
               relative_path: "tenant_a_original.md",
               mime_type:     "text/markdown",
               byte_size:     shared_body.bytesize,
               content_hash:  shared_hash,
               status:        "completed")

        # Reparent the already-signed-in account to tenant_b so current_tenant
        # resolves to tenant B for the upload requests in this describe block.
        # Matches the canonical cross-tenant pattern used elsewhere in this file.
        ActsAsTenant.without_tenant do
          operator = Account.find_by!(email: AuthHelpers::DEFAULT_EMAIL)
          operator.update_columns(tenant_id: tenant_b_id)
        end
      end

      it "creates a new source_document row for tenant_b (not deduped against tenant_a)" do
        # NOTE: RLS (app.tenant_id GUC) switches to tenant_b after the upload
        # request, so `SourceDocument.count` pre/post would compare finch-scoped
        # count to tenant_b-scoped count. Use a filename-specific count instead,
        # which stays 0 before the upload under either tenant's GUC and becomes 1
        # under tenant_b's GUC after the controller sets current_tenant to tenant_b.
        expect {
          post "/projects/#{shared_project_id}/notes/upload",
               params: {
                 notes:          [ upload_file(filename: "tenant_b_upload.md", content: shared_body, content_type: "text/markdown") ],
                 relative_paths: [ "tenant_b_upload.md" ]
               }
        }.to change { SourceDocument.where(filename: "tenant_b_upload.md").count }.by(1)
      end

      it "marks tenant_b's row as pending (not skipped as 'duplicate content_hash')" do
        post "/projects/#{shared_project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "tenant_b_upload.md", content: shared_body, content_type: "text/markdown") ],
               relative_paths: [ "tenant_b_upload.md" ]
             }
        doc = SourceDocument.find_by(filename: "tenant_b_upload.md")
        expect(doc).to be_present
        expect(doc.status).to eq("pending")
        expect(doc.skip_reason).to be_nil
      end

      it "stamps the new row with tenant_b's tenant_id (not tenant_a's)" do
        post "/projects/#{shared_project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "tenant_b_upload.md", content: shared_body, content_type: "text/markdown") ],
               relative_paths: [ "tenant_b_upload.md" ]
             }
        doc = SourceDocument.find_by(filename: "tenant_b_upload.md")
        expect(doc.tenant_id).to eq(tenant_b_id)
        expect(doc.tenant_id).not_to eq(BrainStub::DEFAULT_TENANT_ID)
      end

      it "preserves the new row's content_hash (does NOT null it as a tombstone)" do
        # When the controller skips a row as 'duplicate content_hash' it nulls the
        # content_hash to avoid colliding with the unique index. Asserting the
        # hash is preserved confirms the dedup skip path was NOT taken.
        post "/projects/#{shared_project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "tenant_b_upload.md", content: shared_body, content_type: "text/markdown") ],
               relative_paths: [ "tenant_b_upload.md" ]
             }
        doc = SourceDocument.find_by(filename: "tenant_b_upload.md")
        expect(doc.content_hash).to eq(shared_hash)
      end

      it "enqueues SourceDocumentExtractionJob for tenant_b's upload" do
        # The controller only enqueues extraction for rows where skip_reason is nil.
        # Under the F28 vulnerability, tenant_b's row is marked 'duplicate content_hash'
        # → no job enqueued. After the fix (tenant_id scoping in existing_hashes),
        # the row is pending → job enqueued.
        expect {
          post "/projects/#{shared_project_id}/notes/upload",
               params: {
                 notes:          [ upload_file(filename: "tenant_b_upload.md", content: shared_body, content_type: "text/markdown") ],
                 relative_paths: [ "tenant_b_upload.md" ]
               }
        }.to have_enqueued_job(SourceDocumentExtractionJob).once
      end
    end

    # -------------------------------------------------------------------------
    # Regression guard: same-tenant same-project content_hash collision STILL
    # triggers a dedup skip. Pins the existing dedup behaviour so adding
    # tenant_id scoping doesn't accidentally weaken same-tenant dedup.
    # -------------------------------------------------------------------------
    describe "same-tenant: identical content_hash under same tenant + project" do
      before do
        create(:source_document,
               project_id:    project_id,
               tenant_id:     BrainStub::DEFAULT_TENANT_ID,
               filename:      "same_tenant_original.md",
               relative_path: "same_tenant_original.md",
               mime_type:     "text/markdown",
               byte_size:     shared_body.bytesize,
               content_hash:  shared_hash,
               status:        "completed")
      end

      it "marks the new row as skipped with 'duplicate content_hash'" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "same_tenant_dup.md", content: shared_body, content_type: "text/markdown") ],
               relative_paths: [ "same_tenant_dup.md" ]
             }
        doc = SourceDocument.find_by(filename: "same_tenant_dup.md")
        expect(doc).to be_present
        expect(doc.status).to eq("skipped")
        expect(doc.skip_reason).to eq("duplicate content_hash")
      end

      it "nulls the new row's content_hash (tombstone semantics)" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "same_tenant_dup.md", content: shared_body, content_type: "text/markdown") ],
               relative_paths: [ "same_tenant_dup.md" ]
             }
        doc = SourceDocument.find_by(filename: "same_tenant_dup.md")
        expect(doc.content_hash).to be_nil
      end
    end

    # -------------------------------------------------------------------------
    # Regression guard: existing_hashes pre-fetch must use the .live scope so
    # soft-deleted rows do NOT participate in dedup. Without .live a tombstoned
    # same-tenant row would falsely dedup-block a fresh re-upload of the same
    # content. The schema-level model spec covers this at the index layer; this
    # spec pins it at the controller-query layer (the index alone cannot catch
    # an `existing_hashes` query that drops `.live`).
    # -------------------------------------------------------------------------
    describe "soft-deleted same-tenant row does NOT dedup-block a fresh re-upload" do
      before do
        create(:source_document,
               project_id:    project_id,
               tenant_id:     BrainStub::DEFAULT_TENANT_ID,
               filename:      "soft_deleted_original.md",
               relative_path: "soft_deleted_original.md",
               mime_type:     "text/markdown",
               byte_size:     shared_body.bytesize,
               content_hash:  shared_hash,
               status:        "completed",
               deleted_at:    Time.current)
      end

      it "creates a fresh pending row (not skipped against the soft-deleted row)" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "fresh_after_delete.md", content: shared_body, content_type: "text/markdown") ],
               relative_paths: [ "fresh_after_delete.md" ]
             }
        doc = SourceDocument.find_by(filename: "fresh_after_delete.md")
        expect(doc).to be_present
        expect(doc.status).to eq("pending")
        expect(doc.skip_reason).to be_nil
        expect(doc.content_hash).to eq(shared_hash)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # C11 — .live dedup correctness for soft-deleted rows (F31, F32, papercuts-H)
  #
  # Both the content_hash dedup pre-fetch and the client_batch_id replay
  # detection use the .live scope, so a soft-deleted prior row must NOT block
  # a fresh upload from either path. F31 covers content_hash; F32 covers
  # client_batch_id replay.
  #
  # F31 is also covered by "soft-deleted same-tenant row does NOT dedup-block
  # a fresh re-upload" above; the spec here pins the .live scope behaviour
  # explicitly with an additional invariant — the new row is a wholly fresh
  # upload (status=pending, no skip_reason) AND a NEW SourceDocument is
  # actually created (not a redirect to a phantom batch).
  # ---------------------------------------------------------------------------
  describe "live-scope dedup correctness for soft-deleted prior rows (C11/F31/F32)" do
    let(:body)        { "live-scope dedup body content\n" }
    let(:body_hash)   { Digest::SHA256.hexdigest(body) }
    let(:dead_cbid)   { SecureRandom.uuid }
    let(:dead_batch)  { SecureRandom.uuid }

    # F31: a tombstoned doc with the same (tenant, project, content_hash) must
    # NOT cause the controller's dedup pre-fetch (content_hash IN existing_hashes)
    # to mark the new upload as skipped. The .live scope filter on the dedup
    # query is what makes this safe — without it, the pre-fetched hash set
    # would contain the tombstoned hash and the new upload would be wrongly
    # marked as a "duplicate content_hash" skip.
    describe "F31: tombstoned content_hash does not appear in dedup pre-fetch" do
      before do
        create(:source_document,
               project_id:    project_id,
               tenant_id:     BrainStub::DEFAULT_TENANT_ID,
               filename:      "dead_dup.md",
               relative_path: "dead_dup.md",
               mime_type:     "text/markdown",
               byte_size:     body.bytesize,
               content_hash:  body_hash,
               status:        "completed",
               deleted_at:    Time.current)
      end

      it "creates a new live row (not a skip-row) when the only matching content_hash is on a tombstone" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:          [ upload_file(filename: "fresh_dup.md", content: body, content_type: "text/markdown") ],
                 relative_paths: [ "fresh_dup.md" ]
               }
        }.to change(SourceDocument.live, :count).by(1)
      end

      it "the new row has status=pending (not skipped)" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "fresh_dup_status.md", content: body, content_type: "text/markdown") ],
               relative_paths: [ "fresh_dup_status.md" ]
             }
        doc = SourceDocument.find_by(filename: "fresh_dup_status.md")
        expect(doc.status).to eq("pending")
      end

      it "the new row's skip_reason is nil (no dedup mark)" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "fresh_dup_reason.md", content: body, content_type: "text/markdown") ],
               relative_paths: [ "fresh_dup_reason.md" ]
             }
        doc = SourceDocument.find_by(filename: "fresh_dup_reason.md")
        expect(doc.skip_reason).to be_nil
      end

      it "the new row preserves its content_hash (not nil'd) since dedup did not fire" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:          [ upload_file(filename: "fresh_dup_hash.md", content: body, content_type: "text/markdown") ],
               relative_paths: [ "fresh_dup_hash.md" ]
             }
        doc = SourceDocument.find_by(filename: "fresh_dup_hash.md")
        expect(doc.content_hash).to eq(body_hash)
      end
    end

    # F32: replay detection (client_batch_id idempotency) must use .live so a
    # tombstoned prior batch does not produce a 303 See Other replay redirect
    # for a fresh upload that happens to reuse the same client_batch_id.
    # Without the .live filter, the WHERE (project_id, client_batch_id) clause
    # would surface the tombstone, redirect to project_path with batch=<dead>,
    # and the user's new upload would silently never be persisted.
    describe "F32: tombstoned client_batch_id does not trigger replay redirect" do
      before do
        # A tombstoned row that retains its client_batch_id (e.g. soft-deleted
        # AFTER the original upload completed, before the cbid was nulled).
        # The .live scope filter is what excludes it from replay detection.
        create(:source_document,
               project_id:      project_id,
               tenant_id:       BrainStub::DEFAULT_TENANT_ID,
               filename:        "dead_replay.md",
               relative_path:   "dead_replay.md",
               mime_type:       "text/markdown",
               byte_size:       body.bytesize,
               content_hash:    body_hash,
               status:          "completed",
               client_batch_id: dead_cbid,
               upload_batch_id: dead_batch,
               deleted_at:      Time.current)
      end

      it "creates a new row instead of short-circuiting via redirect" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:           [ upload_file(filename: "fresh_replay.md", content: "different content\n", content_type: "text/markdown") ],
                 relative_paths:  [ "fresh_replay.md" ],
                 client_batch_id: dead_cbid
               }
        }.to change(SourceDocument.live, :count).by(1)
      end

      it "does not redirect to the tombstoned batch's upload_batch_id" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "fresh_replay_redir.md", content: "content X\n", content_type: "text/markdown") ],
               relative_paths:  [ "fresh_replay_redir.md" ],
               client_batch_id: dead_cbid
             }
        expect(response).not_to redirect_to("/projects/#{project_id}?batch=#{dead_batch}")
      end

      it "the response status is 303 See Other to the new upload's batch (not the tombstone's)" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "fresh_replay_303.md", content: "content Y\n", content_type: "text/markdown") ],
               relative_paths:  [ "fresh_replay_303.md" ],
               client_batch_id: dead_cbid
             }
        expect(response).to have_http_status(:see_other)
        new_doc = SourceDocument.find_by(filename: "fresh_replay_303.md")
        expect(new_doc).to be_present
        expect(new_doc.upload_batch_id).not_to eq(dead_batch)
        expect(response).to redirect_to("/projects/#{project_id}?batch=#{new_doc.upload_batch_id}")
      end

      it "the new row persists the same client_batch_id (not nil'd by replay logic)" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "fresh_replay_cbid.md", content: "content Z\n", content_type: "text/markdown") ],
               relative_paths:  [ "fresh_replay_cbid.md" ],
               client_batch_id: dead_cbid
             }
        new_doc = SourceDocument.find_by(filename: "fresh_replay_cbid.md")
        expect(new_doc.client_batch_id).to eq(dead_cbid)
      end

      it "the new row is not flagged as a duplicate skip" do
        # Sanity guard: distinct content + tombstoned cbid must take the happy
        # upload path, not be retroactively wedged into a skip state.
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "fresh_replay_skip.md", content: "content W\n", content_type: "text/markdown") ],
               relative_paths:  [ "fresh_replay_skip.md" ],
               client_batch_id: dead_cbid
             }
        new_doc = SourceDocument.find_by(filename: "fresh_replay_skip.md")
        expect(new_doc.status).to eq("pending")
        expect(new_doc.skip_reason).to be_nil
      end
    end
  end

  # UUID input sanitisation (sauce-i6xu)
  #
  # The controller calls `.to_s.strip.presence` before matching against the UUID
  # regex. Inputs with surrounding whitespace are trimmed and accepted as valid
  # UUIDs. Array/Hash inputs coerce to a non-UUID string via `.to_s` and are
  # treated as absent, preventing TypeError on malformed input.
  describe "UUID input sanitisation" do
    let(:valid_cbid) { SecureRandom.uuid }

    # Whitespace-padded UUID is normalised and accepted as the cbid.
    # After stripping, it's a valid UUID → the row should be persisted with
    # the TRIMMED uuid as client_batch_id (not nil, not the padded version).
    describe "leading/trailing whitespace is stripped and the UUID is accepted" do
      let(:padded_cbid) { " #{valid_cbid}\n" }

      it "persists the row with the trimmed UUID as client_batch_id" do
        # Current code: .presence sees a non-blank string, then .match? fails on
        # the padded value → cbid treated as nil → saved as nil.
        # After fix: .to_s.strip.presence → trimmed value matches regex → cbid stored.
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "padded.md", content: "padded uuid test", content_type: "text/markdown") ],
               relative_paths:  [ "padded.md" ],
               client_batch_id: padded_cbid
             }
        doc = SourceDocument.find_by(filename: "padded.md")
        expect(doc).to be_present
        expect(doc.client_batch_id).to eq(valid_cbid)
      end

      it "treats a subsequent replay with the trimmed UUID as a replay (short-circuits)" do
        # First POST: stores the row with the trimmed cbid.
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "padded_first.md", content: "first upload", content_type: "text/markdown") ],
               relative_paths:  [ "padded_first.md" ],
               client_batch_id: padded_cbid
             }
        first_doc   = SourceDocument.find_by(filename: "padded_first.md")
        first_ub_id = first_doc&.upload_batch_id

        # Second POST with the TRIMMED cbid (no whitespace) → replay.
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:           [ upload_file(filename: "padded_replay.md", content: "replay upload", content_type: "text/markdown") ],
                 relative_paths:  [ "padded_replay.md" ],
                 client_batch_id: valid_cbid
               }
        }.not_to change(SourceDocument, :count)

        expect(response).to redirect_to("/projects/#{project_id}?batch=#{first_ub_id}")
      end
    end

    # Array-shaped client_batch_id is coerced to a string, which does not
    # match the UUID regex, and is therefore treated as absent (no 500, fresh row,
    # client_batch_id stored as nil).
    describe "array-shaped client_batch_id is treated as absent (no 500)" do
      it "succeeds and creates a row when client_batch_id is an array" do
        # Current code: params[:client_batch_id] is an array; .presence returns
        # the array (truthy); .match? on an Array raises TypeError on Ruby ≥ 3.
        # After fix: .to_s on an Array produces something like '["a", "b"]'
        # which fails the UUID regex → treated as absent.
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:           [ upload_file(filename: "arr_cbid.md", content: "array cbid", content_type: "text/markdown") ],
                 relative_paths:  [ "arr_cbid.md" ],
                 "client_batch_id[]" => [ "a", "b" ]
               }
        }.to change(SourceDocument, :count).by(1)
        expect(response).to have_http_status(:see_other)
      end

      it "stores client_batch_id as nil when param is array-shaped" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "arr_cbid.md", content: "array cbid", content_type: "text/markdown") ],
               relative_paths:  [ "arr_cbid.md" ],
               "client_batch_id[]" => [ "a", "b" ]
             }
        doc = SourceDocument.find_by(filename: "arr_cbid.md")
        expect(doc.client_batch_id).to be_nil
      end
    end

    # Uppercase UUID is accepted (regex uses /i flag).
    # PostgreSQL normalises stored UUID values to lowercase, so we assert
    # that the stored client_batch_id is the downcase equivalent (not nil),
    # confirming the regex accepted it rather than treating it as absent.
    describe "uppercase UUID is accepted by the regex (/i flag)" do
      let(:uppercase_cbid) { "A1B2C3D4-E5F6-4A7B-8C9D-0E1F2A3B4C5D" }

      it "stores a non-nil client_batch_id when an uppercase UUID is submitted" do
        # Regression guard: if the regex loses the /i flag, uppercase UUIDs
        # are treated as absent and cbid is stored as nil. With /i, it matches
        # and is stored (normalised to lowercase by PostgreSQL's uuid column type).
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "upper_cbid.md", content: "uppercase uuid test", content_type: "text/markdown") ],
               relative_paths:  [ "upper_cbid.md" ],
               client_batch_id: uppercase_cbid
             }
        doc = SourceDocument.find_by(filename: "upper_cbid.md")
        expect(doc).to be_present
        # PostgreSQL stores UUIDs lowercased; we assert it equals the downcased
        # version to confirm it was ACCEPTED (not nil'd by a missing /i flag).
        expect(doc.client_batch_id).to eq(uppercase_cbid.downcase)
      end

      it "short-circuits a replay with the same uppercase UUID" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "upper_first.md", content: "first", content_type: "text/markdown") ],
               relative_paths:  [ "upper_first.md" ],
               client_batch_id: uppercase_cbid
             }
        first_ub_id = SourceDocument.find_by(filename: "upper_first.md")&.upload_batch_id

        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:           [ upload_file(filename: "upper_replay.md", content: "replay", content_type: "text/markdown") ],
                 relative_paths:  [ "upper_replay.md" ],
                 client_batch_id: uppercase_cbid
               }
        }.not_to change(SourceDocument, :count)

        expect(response).to redirect_to("/projects/#{project_id}?batch=#{first_ub_id}")
      end
    end
  end

  # Tombstone rows must not poison replay detection
  #
  # When a RecordNotUnique race fires on the content_hash unique index, the
  # controller retries as a tombstone (content_hash: nil, status: skipped).
  # The tombstone's client_batch_id must be cleared to nil so a subsequent
  # replay POST with that cbid finds the legitimate race-winner row, not the
  # tombstone — which would redirect to a batch showing only skipped rows.
  #
  # Fix: clear client_batch_id to nil on the tombstone before the retry save.
  # A tombstone with cbid=nil is invisible to the replay WHERE clause.
  describe "tombstone client_batch_id cleared so replay finds the legitimate batch" do
    let(:cbid_g) { SecureRandom.uuid }

    # ---------------------------------------------------------------------------
    # After a RecordNotUnique retry, the tombstone row has client_batch_id=nil.
    # ---------------------------------------------------------------------------
    describe "tombstone row has client_batch_id=nil after RecordNotUnique retry" do
      it "saves the tombstone row with client_batch_id=nil (not the original cbid)" do
        # Stub: first save on the first SourceDocument raises RecordNotUnique.
        # The controller retries as a tombstone — we assert the tombstone row's
        # client_batch_id is nil after the fix.
        call_count = 0
        real_new = SourceDocument.method(:new)
        allow(SourceDocument).to receive(:new).and_wrap_original do |_m, *args, **kwargs|
          instance = real_new.call(*args, **kwargs)
          call_count += 1
          if call_count == 1
            save_count = 0
            allow(instance).to receive(:save).and_wrap_original do |m|
              save_count += 1
              save_count == 1 ? raise(ActiveRecord::RecordNotUnique) : m.call
            end
          end
          instance
        end

        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "tombstone_cbid.md", content: "will race", content_type: "text/markdown") ],
               relative_paths:  [ "tombstone_cbid.md" ],
               client_batch_id: cbid_g
             }

        tombstone = SourceDocument.find_by(filename: "tombstone_cbid.md")
        expect(tombstone).to be_present
        expect(tombstone.status).to eq("skipped")
        expect(tombstone.skip_reason).to eq("duplicate content_hash")
        expect(tombstone.client_batch_id).to be_nil
      end
    end

    # ---------------------------------------------------------------------------
    # Replay with the original cbid after a tombstone must redirect to the
    # race-winner batch, not the tombstone batch. Uses factory fixtures
    # representing the desired state: tombstone has cbid=nil, race-winner has cbid.
    # ---------------------------------------------------------------------------
    describe "replay after tombstone redirects to the race-winner batch" do
      let(:ub_legitimate) { SecureRandom.uuid }
      let(:ub_tombstone)  { SecureRandom.uuid }

      before do
        # Race-winner row — has the cbid, contains the real content.
        create(:source_document,
               project_id:      project_id,
               tenant_id:       BrainStub::DEFAULT_TENANT_ID,
               client_batch_id: cbid_g,
               upload_batch_id: ub_legitimate,
               filename:        "race_winner.md",
               relative_path:   "race_winner.md",
               mime_type:       "text/markdown",
               byte_size:       20,
               content_hash:    Digest::SHA256.hexdigest("race winner content"),
               status:          "completed")

        # Tombstone row — cbid=nil (the desired post-fix state). Its upload_batch_id
        # is ub_tombstone. If the bug persisted (cbid=cbid_g on the tombstone and
        # the tombstone were found first), the replay would go to ub_tombstone.
        create(:source_document,
               project_id:      project_id,
               tenant_id:       BrainStub::DEFAULT_TENANT_ID,
               client_batch_id: nil,
               upload_batch_id: ub_tombstone,
               filename:        "race_tombstone.md",
               relative_path:   "race_tombstone.md",
               mime_type:       "text/markdown",
               byte_size:       20,
               content_hash:    nil,
               status:          "skipped",
               skip_reason:     "duplicate content_hash")
      end

      it "redirects to the legitimate batch, not the tombstone batch" do
        post "/projects/#{project_id}/notes/upload",
             params: {
               notes:           [ upload_file(filename: "replay_g.md", content: "replay attempt", content_type: "text/markdown") ],
               relative_paths:  [ "replay_g.md" ],
               client_batch_id: cbid_g
             }
        expect(response).to redirect_to("/projects/#{project_id}?batch=#{ub_legitimate}")
        expect(response).not_to redirect_to("/projects/#{project_id}?batch=#{ub_tombstone}")
      end

      it "does not create a new row (replay short-circuits via race-winner)" do
        expect {
          post "/projects/#{project_id}/notes/upload",
               params: {
                 notes:           [ upload_file(filename: "replay_g.md", content: "replay attempt", content_type: "text/markdown") ],
                 relative_paths:  [ "replay_g.md" ],
                 client_batch_id: cbid_g
               }
        }.not_to change(SourceDocument, :count)
      end
    end
  end

  # Replay lookup is deterministic — oldest row wins
  #
  # `SourceDocument.where(...).order(created_at: :asc).first` ensures the
  # oldest row always wins when multiple rows share the same
  # (project_id, client_batch_id). Without ORDER BY the result is non-
  # deterministic across PostgreSQL heap scans.
  #
  # To make the spec reliably catch a missing ORDER BY: we insert the
  # NEWER row FIRST (giving it a lower heap OID). Without ORDER BY,
  # PostgreSQL's sequential scan returns it first — so the redirect goes
  # to ub_new (wrong). With ORDER BY created_at ASC, the older row wins
  # regardless of heap order.
  describe "replay lookup is deterministic (oldest row wins)" do
    let(:cbid_h)   { SecureRandom.uuid }
    let(:ub_old)   { SecureRandom.uuid }
    let(:ub_new)   { SecureRandom.uuid }
    let(:old_time) { 1.hour.ago.change(usec: 0) }

    before do
      # Insert the NEWER row first so it sits lower in the heap. Without ORDER BY,
      # a sequential scan will tend to return this row first (non-deterministic
      # but reliably wrong in a clean test-DB environment where heap order =
      # insertion order). With ORDER BY created_at ASC, the older row wins.
      create(:source_document,
             project_id:      project_id,
             tenant_id:       BrainStub::DEFAULT_TENANT_ID,
             client_batch_id: cbid_h,
             upload_batch_id: ub_new,
             filename:        "order_new.md",
             relative_path:   "order_new.md",
             mime_type:       "text/markdown",
             byte_size:       10,
             content_hash:    Digest::SHA256.hexdigest("order_new"),
             status:          "completed",
             created_at:      Time.current,
             updated_at:      Time.current)

      # Insert the OLDER row second (later in heap). Only ORDER BY can surface it.
      create(:source_document,
             project_id:      project_id,
             tenant_id:       BrainStub::DEFAULT_TENANT_ID,
             client_batch_id: cbid_h,
             upload_batch_id: ub_old,
             filename:        "order_old.md",
             relative_path:   "order_old.md",
             mime_type:       "text/markdown",
             byte_size:       10,
             content_hash:    Digest::SHA256.hexdigest("order_old"),
             status:          "completed",
             created_at:      old_time,
             updated_at:      old_time)
    end

    it "redirects to the OLDEST row's upload_batch_id (created_at ASC ordering)" do
      # Without ORDER BY: PostgreSQL heap scan tends to return ub_new (inserted first).
      # With ORDER BY created_at ASC: always returns ub_old (smaller created_at).
      post "/projects/#{project_id}/notes/upload",
           params: {
             notes:           [ upload_file(filename: "order_replay.md", content: "ordering test", content_type: "text/markdown") ],
             relative_paths:  [ "order_replay.md" ],
             client_batch_id: cbid_h
           }
      expect(response).to redirect_to("/projects/#{project_id}?batch=#{ub_old}")
    end

    it "does NOT redirect to the NEWER row's upload_batch_id" do
      post "/projects/#{project_id}/notes/upload",
           params: {
             notes:           [ upload_file(filename: "order_replay.md", content: "ordering test", content_type: "text/markdown") ],
             relative_paths:  [ "order_replay.md" ],
             client_batch_id: cbid_h
           }
      expect(response).not_to redirect_to("/projects/#{project_id}?batch=#{ub_new}")
    end
  end

  # ---------------------------------------------------------------------------
  # TenantMismatch rescue
  #
  # BrainClient::TenantMismatch (< StandardError) is raised by BrainClient when
  # the X-Finch-Resolved-Tenant header in the Brain response does not match the
  # tenant the request was issued for. Because TenantMismatch is NOT a subclass
  # of UpstreamError, the existing rescue BrainClient::TenantRequired,
  # BrainClient::UpstreamError clause does not catch it — it would bubble to
  # ApplicationController#rescue_from, which renders a plain-text 503 inside a
  # form POST (bad UX). The controller must rescue it explicitly, emit telemetry,
  # and redirect with flash instead.
  # ---------------------------------------------------------------------------
  describe "BrainClient::TenantMismatch on project lookup" do
    before do
      brain = instance_double(BrainClient)
      allow(BrainClient).to receive(:new).and_return(brain)
      allow(brain).to receive(:get_project).and_raise(
        BrainClient::TenantMismatch.new("resolved tenant mismatch: expected #{BrainStub::DEFAULT_TENANT_ID} got other-tenant")
      )
    end

    it "redirects to projects_path" do
      post "/projects/#{project_id}/notes/upload",
           params: { notes: [ upload_file(filename: "a.md", content: "hello") ],
                     relative_paths: [ "a.md" ] }
      expect(response).to redirect_to(projects_path)
    end

    it "sets an alert flash with TENANT_MISMATCH_MSG" do
      post "/projects/#{project_id}/notes/upload",
           params: { notes: [ upload_file(filename: "a.md", content: "hello") ],
                     relative_paths: [ "a.md" ] }
      expect(flash[:alert]).to eq(ApplicationController::TENANT_MISMATCH_MSG)
    end

    it "logs the mismatch with account, tenant, and project context" do
      account = Account.find_by!(email: AuthHelpers::DEFAULT_EMAIL)
      allow(Rails.logger).to receive(:error).and_call_original
      post "/projects/#{project_id}/notes/upload",
           params: { notes: [ upload_file(filename: "a.md", content: "hello") ],
                     relative_paths: [ "a.md" ] }
      expected_suffix = "account=#{account.id} tenant=#{account.tenant_id} project=#{project_id}"
      expect(Rails.logger).to have_received(:error)
        .with(/\A\[BrainClient\] TenantMismatch: .* #{Regexp.escape(expected_suffix)}\z/)
    end

    it "does not persist any source_document rows" do
      expect {
        post "/projects/#{project_id}/notes/upload",
             params: { notes: [ upload_file(filename: "a.md", content: "hello") ],
                       relative_paths: [ "a.md" ] }
      }.not_to change(SourceDocument, :count)
    end
  end

  # ---------------------------------------------------------------------------
  # TenantRequired rescue
  #
  # BrainClient::TenantRequired (< ArgumentError) is raised when the client is
  # constructed without a tenant_id. It is NOT a subclass of UpstreamError, so
  # the controller rescues it explicitly alongside UpstreamError. Both branches
  # redirect to projects_path with an alert flash rather than rendering 503 —
  # a POST has no page to surface an inline error on.
  # ---------------------------------------------------------------------------
  describe "BrainClient::TenantRequired on project lookup" do
    before do
      brain = instance_double(BrainClient)
      allow(BrainClient).to receive(:new).and_return(brain)
      allow(brain).to receive(:get_project).and_raise(BrainClient::TenantRequired)
    end

    it "redirects to projects_path" do
      post "/projects/#{project_id}/notes/upload",
           params: { notes: [ upload_file(filename: "a.md", content: "hello") ],
                     relative_paths: [ "a.md" ] }
      expect(response).to redirect_to(projects_path)
    end

    it "sets an alert flash mentioning Brain unavailability" do
      post "/projects/#{project_id}/notes/upload",
           params: { notes: [ upload_file(filename: "a.md", content: "hello") ],
                     relative_paths: [ "a.md" ] }
      expect(flash[:alert]).to match(/Brain is currently unavailable/i)
    end

    it "does not persist any source_document rows" do
      expect {
        post "/projects/#{project_id}/notes/upload",
             params: { notes: [ upload_file(filename: "a.md", content: "hello") ],
                       relative_paths: [ "a.md" ] }
      }.not_to change(SourceDocument, :count)
    end
  end
end
