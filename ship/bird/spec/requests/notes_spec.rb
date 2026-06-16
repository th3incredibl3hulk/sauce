# frozen_string_literal: true

# NotesController request spec.
#
# Routes asserted:
#   GET    /notes/:id  -> NotesController#show — placeholder editor page
#   DELETE /notes/:id  -> NotesController#destroy — proxies BrainClient#delete_note
require "rails_helper"

RSpec.describe "Notes requests", type: :request do
  include BrainStub
  include FinchTenantSetup

  before { sign_in }

  let(:project_id) { "5e2ef45a-0000-0000-0000-bbbbbbbbbbbb" }
  let(:note_id)    { "note-aaa-111" }

  # ---------------------------------------------------------------------------
  # GET /notes/:id — placeholder editor page
  # ---------------------------------------------------------------------------
  describe "GET /notes/:id" do
    let(:note) do
      {
        "id"          => note_id,
        "project_id"  => project_id,
        "title"       => "My Note Title",
        "type"        => "spec",
        "body"        => "# Heading\n\nA body line.",
        "frontmatter" => {},
        "aliases"     => []
      }
    end

    context "when Brain returns the note" do
      before { stub_brain_get_note(id: note_id, returning: note) }

      it "responds with 200 OK" do
        get "/notes/#{note_id}"
        expect(response).to have_http_status(:ok)
      end

      it "renders the note title as the heading" do
        get "/notes/#{note_id}"
        expect(response.body).to include("My Note Title")
      end

      # The original placeholder "Content editor" stub is replaced by the real
      # editor: a <form> POSTing PATCH to /notes/:id and a body region with
      # data-controller="note-body". Eyebrow text is no longer required (the
      # title is now an input, not a styled heading).
      it "renders the editor form posting PATCH to /notes/:id" do
        get "/notes/#{note_id}"
        # Either action="/notes/:id" with a _method=patch hidden input,
        # or a literal PATCH form. Both are acceptable Rails idioms.
        expect(response.body).to include("/notes/#{note_id}")
        expect(response.body).to match(/name="_method"\s+value="patch"|method="patch"/i)
      end

      it "renders the markdown body region with data-controller=\"note-body\"" do
        get "/notes/#{note_id}"
        expect(response.body).to match(/data-controller="[^"]*\bnote-body\b[^"]*"/)
      end

      it "embeds the raw markdown body in data-markdown-source" do
        get "/notes/#{note_id}"
        expect(response.body).to match(/data-markdown-source="[^"]*Heading[^"]*/)
      end

      it "renders inside a turbo-frame#note-pane so it swaps into the right pane" do
        get "/notes/#{note_id}"
        expect(response.body).to include('id="note-pane"')
        expect(response.body).to match(%r{<turbo-frame[^>]+id="note-pane"})
      end
    end

    context "when Brain returns 404 (not_found)" do
      before do
        stub_brain_get_note_not_found(id: note_id)
        # follow_redirect! lands on /projects -> ProjectsController#index
        stub_brain_list_projects(returning: [])
      end

      it "redirects to /projects with a friendly notice" do
        get "/notes/#{note_id}"
        expect(response).to have_http_status(:see_other).or have_http_status(:found)
        expect(response).to redirect_to("/projects")
      end

      it "sets a 'Not found.' alert (indistinguishable from cross-tenant path)" do
        get "/notes/#{note_id}"
        follow_redirect!
        expect(response.body).to include("Not found.")
      end
    end

    context "when Brain is unavailable" do
      before do
        WebMock.stub_request(:get, %r{/v1/notes/#{Regexp.escape(note_id)}\z}).to_raise(Errno::ECONNREFUSED)
      end

      it "responds with 503 Service Unavailable" do
        get "/notes/#{note_id}"
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders the styled unavailable pane (not unstyled plain text)" do
        get "/notes/#{note_id}"
        # Wrapped in turbo-frame#note-pane so a Turbo Frame nav swaps the
        # alert into the right pane instead of replacing the whole page
        # with raw text.
        expect(response.body).to include('id="note-pane"')
        expect(response.body).to match(%r{<turbo-frame[^>]+id="note-pane"})
        expect(response.body).to match(/role="alert"/)
        expect(response.body).to include(Notes::NotePaneComponent::UNAVAILABLE_MSG)
      end
    end

    # BrainClient::TenantRequired must NOT escape as a 500.
    #
    # `TenantRequired < ArgumentError` (NOT < UpstreamError) — see
    # app/services/brain_client.rb:60. NotesController#show rescues
    # BrainClient::NotFound and BrainClient::UpstreamError but has NO rescue
    # for TenantRequired. If `current_tenant_id` is unexpectedly nil/empty
    # (session edge cases, mid-deploy migrations, partial logout), the call
    # raises and surfaces as a Rails 500 — exposing an internal-state error
    # to the user. The controller MUST translate it into a user-facing
    # 4xx/5xx response.
    context "when BrainClient raises TenantRequired (current_tenant_id missing)" do
      before do
        instance = instance_double(BrainClient)
        allow(BrainClient).to receive(:new).and_return(instance)
        allow(instance).to receive(:get_note).and_raise(
          BrainClient::TenantRequired,
          "tenant_id is required for this method — pass tenant_id: to BrainClient.new"
        )
      end

      it "does not return a 500 (must be rescued, not escape as ISE)" do
        get "/notes/#{note_id}"
        expect(response.status).not_to eq(500),
          "expected TenantRequired to be rescued, but got 500: #{response.body[0, 400]}"
      end

      it "responds with a 4xx or 5xx status that is NOT 500" do
        # 422 (the user's session is broken) and 503 (Brain reachable but
        # we can't make the call) are both reasonable; the contract is
        # "anything but 500". This pins the raise-not-rescued symptom.
        get "/notes/#{note_id}"
        acceptable = [ 401, 403, 422, 503 ]
        expect(acceptable).to include(response.status),
          "expected one of #{acceptable.inspect}, got #{response.status}"
      end
    end

    # BrainClient::MissingSecret rescue (handled in ApplicationController).
    # If the BIRD_BRAIN_SHARED_SECRET env var is missing, BrainClient.new raises
    # MissingSecret on first instantiation. The rescue renders a plain 503
    # directly — it deliberately does NOT redirect to /projects, because
    # ProjectsController#index also depends on Brain and would loop.
    context "when Brain client is misconfigured (MissingSecret)" do
      before do
        allow(BrainClient).to receive(:new).and_raise(
          BrainClient::MissingSecret, "BIRD_BRAIN_SHARED_SECRET is unset"
        )
      end

      it "renders 503 Service Unavailable (not a redirect)" do
        get "/notes/#{note_id}"
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders the misconfigured message in the response body" do
        get "/notes/#{note_id}"
        expect(response.body).to include(ApplicationController::MISSING_SECRET_MSG)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # DELETE /notes/:id
  # ---------------------------------------------------------------------------
  describe "DELETE /notes/:id" do
    # follow_redirect! after destroy lands on /projects/:id?tab=notes which
    # drives a get_project + list_notes pair. Stub them once at the describe
    # level so each context only needs to register its own delete behaviour.
    let(:project) { { "id" => project_id, "name" => "Parent Project" } }

    before { stub_brain_get_project(id: project_id, returning: project) }

    context "when Brain returns 204 (success)" do
      before { stub_brain_delete_note(id: note_id) }

      it "responds with 303 See Other (redirect)" do
        delete "/notes/#{note_id}", params: { project_id: project_id }
        expect(response).to have_http_status(:see_other)
      end

      it "redirects back to the parent project's notes tab" do
        delete "/notes/#{note_id}", params: { project_id: project_id }
        expect(response).to redirect_to("/projects/#{project_id}?tab=notes")
      end

      it "sets a 'Note deleted.' flash notice" do
        delete "/notes/#{note_id}", params: { project_id: project_id }
        follow_redirect!
        expect(response.body).to include("Note deleted.")
      end

      it "issues a single DELETE to Brain at /v1/notes/:id" do
        delete "/notes/#{note_id}", params: { project_id: project_id }
        expect(WebMock).to have_requested(:delete, %r{/v1/notes/#{Regexp.escape(note_id)}\z}).once
      end
    end

    context "when Brain returns 404 (race — note already gone)" do
      before { stub_brain_delete_note_not_found(id: note_id) }

      it "redirects to /projects/:id?tab=notes (still see_other)" do
        delete "/notes/#{note_id}", params: { project_id: project_id }
        expect(response).to have_http_status(:see_other)
        expect(response).to redirect_to("/projects/#{project_id}?tab=notes")
      end

      it "sets a 'Note no longer exists.' flash notice" do
        delete "/notes/#{note_id}", params: { project_id: project_id }
        follow_redirect!
        expect(response.body).to include("Note no longer exists.")
      end
    end

    context "when Brain is unavailable on delete" do
      before { stub_brain_delete_note_unavailable(id: note_id) }

      it "redirects back to the project notes tab (303 See Other)" do
        delete "/notes/#{note_id}", params: { project_id: project_id }
        expect(response).to have_http_status(:see_other)
        expect(response).to redirect_to("/projects/#{project_id}?tab=notes")
      end

      it "sets a 'Could not delete note' flash alert" do
        delete "/notes/#{note_id}", params: { project_id: project_id }
        follow_redirect!
        expect(response.body).to include(NotesController::NOTE_DELETE_FAILED_MSG)
      end
    end

    context "when project_id param is missing" do
      before { stub_brain_delete_note(id: note_id) }

      # Without project_id we can't redirect back to /projects/:id?tab=notes.
      # Fall back to /projects with see_other.
      it "redirects to /projects when no project_id is supplied" do
        delete "/notes/#{note_id}"
        expect(response).to redirect_to("/projects")
      end

      it "still issues the DELETE to Brain" do
        delete "/notes/#{note_id}"
        expect(WebMock).to have_requested(:delete, %r{/v1/notes/#{Regexp.escape(note_id)}\z}).once
      end
    end

    context "when project_id is not a UUID" do
      before { stub_brain_delete_note(id: note_id) }

      # Strict UUID regex rejects anything else; falls back to /projects so a
      # malformed value can never be interpolated into the redirect target.
      it "redirects to /projects (not the malformed value)" do
        delete "/notes/#{note_id}", params: { project_id: "../etc/passwd" }
        expect(response).to redirect_to("/projects")
      end

      it "rejects a UUID-shaped value with non-hex characters (regex must use \\h, not \\w)" do
        # gggggggg-... matches \w{8} but not \h{8} — pin the hex restriction.
        delete "/notes/#{note_id}",
               params: { project_id: "gggggggg-0000-0000-0000-000000000000" }
        expect(response).to redirect_to("/projects")
      end

      it "rejects a UUID embedded in a longer hostile string (regex must be \\A...\\z anchored)" do
        # Without \A and \z anchors a leading payload could smuggle a
        # malformed value past the guard while still embedding a real UUID.
        delete "/notes/#{note_id}",
               params: { project_id: "evil/#{project_id}" }
        expect(response).to redirect_to("/projects")
      end
    end

    # BrainClient::TenantRequired must NOT escape as 500.
    #
    # `TenantRequired < ArgumentError` (NOT < UpstreamError); the destroy
    # action's rescue clause groups it with UpstreamError so a missing
    # current_tenant_id during DELETE doesn't surface as a Rails 500.
    # Mirrors the show-action TenantRequired context above.
    context "when BrainClient raises TenantRequired" do
      before do
        instance = instance_double(BrainClient)
        allow(BrainClient).to receive(:new).and_return(instance)
        allow(instance).to receive(:delete_note).and_raise(
          BrainClient::TenantRequired,
          "tenant_id is required for this method — pass tenant_id: to BrainClient.new"
        )
      end

      it "does not return a 500 (must be rescued, not escape as ISE)" do
        delete "/notes/#{note_id}", params: { project_id: project_id }
        expect(response.status).not_to eq(500),
          "expected TenantRequired to be rescued, but got 500: #{response.body[0, 400]}"
      end

      it "redirects back to the project notes tab (303 See Other), mirroring the unavailable path" do
        delete "/notes/#{note_id}", params: { project_id: project_id }
        expect(response).to have_http_status(:see_other),
          "expected see_other from the rescue, got #{response.status}"
        expect(response).to redirect_to("/projects/#{project_id}?tab=notes")
      end

      it "sets the NOTE_DELETE_FAILED_MSG flash alert (matches the unavailable rescue branch)" do
        # Assert via flash[:alert] rather than follow_redirect! — the
        # BrainClient.new override means a follow-up request would hit the
        # same instance_double and fail on an unstubbed get_project call.
        # The contract under test is the rescue branch's alert assignment.
        delete "/notes/#{note_id}", params: { project_id: project_id }
        expect(flash[:alert]).to eq(NotesController::NOTE_DELETE_FAILED_MSG),
          "expected flash[:alert] to be NOTE_DELETE_FAILED_MSG from the TenantRequired rescue, got #{flash[:alert].inspect}"
      end
    end
  end

  # ---------------------------------------------------------------------------
  # PATCH /notes/:id — click-to-edit save flow.
  #
  # Form params (Rails-canonical, nested under `note[...]`):
  #   note[title]              => string
  #   note[body]               => string (markdown source)
  #   note[type]               => string (frontmatter "type"; sent at top level)
  #   note[aliases]            => comma-separated string; controller splits + trims
  #   note[frontmatter][tags]  => comma-separated string; controller splits + trims
  #
  # Behaviour summary:
  #   200 from Brain      → re-render Notes::NotePaneComponent inside
  #                         turbo-frame#note-pane with the updated note
  #   404 from Brain      → see_other redirect to /projects/:project_id?tab=notes
  #                         with "Note no longer exists." (mirrors #destroy)
  #   503/network         → service_unavailable, render styled unavailable pane
  #                         (mirrors #show)
  #   ValidationError 400 → re-render the editor with user's typed values
  #                         preserved + an inline error message
  # ---------------------------------------------------------------------------
  describe "PATCH /notes/:id" do
    let(:updated_body) { "# Updated\n\nNew **markdown** content." }

    let(:returned_note) do
      {
        "id"          => note_id,
        "project_id"  => project_id,
        "title"       => "Updated Title",
        "type"        => "spec",
        "body"        => updated_body,
        "frontmatter" => { "tags" => [ "alpha", "beta" ] },
        "aliases"     => [ "u1", "u2" ]
      }
    end

    let(:base_form_params) do
      {
        note: {
          title:       "Updated Title",
          body:        updated_body,
          type:        "spec",
          aliases:     "u1, u2",
          frontmatter: { tags: "alpha, beta" }
        }
      }
    end

    # -------------------------------------------------------------------------
    # Happy path — 200 OK from Brain
    # -------------------------------------------------------------------------
    context "when Brain accepts the update (200)" do
      before do
        stub_brain_get_note(id: note_id, returning: returned_note, stub_list_projects: false)
        stub_brain_replace_note(id: note_id, returning: returned_note)
      end

      it "responds with 200 OK" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response).to have_http_status(:ok)
      end

      it "issues a single PUT to Brain at /v1/notes/:id" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z}).once
      end

      it "sends title and body in the JSON body to Brain (full-replace semantics)" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(body: hash_including("title" => "Updated Title", "body" => updated_body))
      end

      it "sends the type field to Brain when present" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(body: hash_including("type" => "spec"))
      end

      it "splits the comma-separated aliases string into a JSON array (with whitespace trimmed)" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(body: hash_including("aliases" => [ "u1", "u2" ]))
      end

      it "splits the comma-separated tags into the frontmatter.tags array" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with { |req|
            payload = JSON.parse(req.body)
            fm = payload["frontmatter"]
            fm.is_a?(Hash) && fm["tags"] == [ "alpha", "beta" ]
          }
      end

      it "forwards the X-Finch-Tenant header derived from current_tenant_id" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(headers: { "X-Finch-Tenant" => BrainStub::DEFAULT_TENANT_ID })
      end

      it "renders the response inside turbo-frame#note-pane (so a Turbo Frame submit swaps in place)" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response.body).to match(%r{<turbo-frame[^>]+id="note-pane"})
      end

      it "renders the updated title in the response" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response.body).to include("Updated Title")
      end

      it "renders the markdown body as RENDERED HTML (preview), not as a textarea, after save" do
        patch "/notes/#{note_id}", params: base_form_params
        # Server-rendered preview: the heading from the markdown is now an <h1>.
        expect(response.body).to match(%r{<h1[^>]*>\s*Updated\s*</h1>}m)
        # And the bold inline element survives.
        expect(response.body).to match(%r{<strong>markdown</strong>})
      end
    end

    # -------------------------------------------------------------------------
    # Aliases edge cases — empty / blank string semantics
    # -------------------------------------------------------------------------
    context "with aliases as a blank string" do
      before do
        stub_brain_get_note(id: note_id, returning: returned_note, stub_list_projects: false)
        stub_brain_replace_note(id: note_id, returning: returned_note)
      end

      it "sends aliases as [] (NOT [\"\"]) when the user submits a blank aliases field" do
        params = base_form_params.deep_dup
        params[:note][:aliases] = ""
        patch "/notes/#{note_id}", params: params
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(body: hash_including("aliases" => []))
      end

      it "sends aliases as [] when the field contains only commas/whitespace" do
        params = base_form_params.deep_dup
        params[:note][:aliases] = " , , "
        patch "/notes/#{note_id}", params: params
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(body: hash_including("aliases" => []))
      end

      it "trims whitespace on each comma-separated alias entry" do
        params = base_form_params.deep_dup
        params[:note][:aliases] = "  foo  ,bar  ,  baz"
        patch "/notes/#{note_id}", params: params
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(body: hash_including("aliases" => [ "foo", "bar", "baz" ]))
      end
    end

    # -------------------------------------------------------------------------
    # If-Match header forwarding (sauce-mihn) — M3
    # When note[version] is present in form params the controller must forward
    # it as a quoted If-Match header so Brain can enforce optimistic locking.
    # -------------------------------------------------------------------------
    context "when note[version] is present in form params" do
      before do
        stub_brain_get_note(id: note_id, returning: returned_note, stub_list_projects: false)
        stub_brain_replace_note(id: note_id, returning: returned_note)
      end

      it "sends If-Match with the quoted version to Brain" do
        params = base_form_params.deep_dup
        params[:note][:version] = "1"
        patch "/notes/#{note_id}", params: params
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(headers: { "If-Match" => '"1"' })
      end

      it "does NOT send If-Match when note[version] is absent" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(WebMock).not_to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(headers: { "If-Match" => anything })
      end

      it "does NOT send If-Match when note[version] is zero" do
        params = base_form_params.deep_dup
        params[:note][:version] = "0"
        patch "/notes/#{note_id}", params: params
        expect(WebMock).not_to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with(headers: { "If-Match" => anything })
      end
    end

    # -------------------------------------------------------------------------
    # Tags edge cases — same comma-split semantics as aliases
    # -------------------------------------------------------------------------
    context "with frontmatter tags as a blank string" do
      before do
        stub_brain_get_note(id: note_id, returning: returned_note, stub_list_projects: false)
        stub_brain_replace_note(id: note_id, returning: returned_note)
      end

      it "sends frontmatter.tags as [] when the user submits a blank tags field" do
        params = base_form_params.deep_dup
        params[:note][:frontmatter][:tags] = ""
        patch "/notes/#{note_id}", params: params
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with { |req|
            payload = JSON.parse(req.body)
            fm = payload["frontmatter"]
            fm.is_a?(Hash) && fm["tags"] == []
          }
      end
    end

    # -------------------------------------------------------------------------
    # Brain says note is gone — mirror destroy's friendly redirect
    # -------------------------------------------------------------------------
    context "when Brain returns 404 (not_found)" do
      before do
        stub_brain_get_note(id: note_id, returning: returned_note, stub_list_projects: false)
        stub_brain_replace_note_not_found(id: note_id)
        stub_brain_get_project(id: project_id, returning: { "id" => project_id, "name" => "Parent" })
      end

      it "redirects to /projects/:project_id?tab=notes (303 See Other)" do
        patch "/notes/#{note_id}", params: base_form_params.merge(project_id: project_id)
        expect(response).to have_http_status(:see_other)
        expect(response).to redirect_to("/projects/#{project_id}?tab=notes")
      end

      it "sets a 'Note no longer exists.' flash notice" do
        patch "/notes/#{note_id}", params: base_form_params.merge(project_id: project_id)
        follow_redirect!
        expect(response.body).to include("Note no longer exists.")
      end

      it "falls back to /projects when project_id is missing" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response).to redirect_to("/projects")
      end
    end

    # -------------------------------------------------------------------------
    # Brain unavailable / network failure
    # -------------------------------------------------------------------------
    context "when Brain is unavailable on update" do
      before do
        stub_brain_get_note(id: note_id, returning: returned_note, stub_list_projects: false)
        stub_brain_replace_note_unavailable(id: note_id)
      end

      it "responds with 503 Service Unavailable" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response).to have_http_status(:service_unavailable)
      end

      # The previous behaviour rendered the styled unavailable pane on UPDATE,
      # throwing away the user's typed body. The SHOW path's unavailable pane
      # is fine (no user input to preserve); the UPDATE path must keep the
      # user in the editor with their typing intact and surface an inline
      # error so they can retry without losing their work.
      #
      # Behavior wanted:
      #   - status 503
      #   - response renders the EDITOR (form + textarea[name="note[body]"])
      #     with the user's typed body preserved
      #   - response includes an inline error message
      #     (NOTE_UPDATE_FAILED_MSG: "Save failed — Brain is currently
      #     unavailable. Try again.")
      #
      # The block below has been flattened into this context to satisfy
      # RSpec/NestedGroups; `mid_edit_params` is a method (not a `let`) so
      # the example group stays under the RSpec/MultipleMemoizedHelpers limit.
      def mid_edit_params
        params = base_form_params.deep_dup
        params[:note][:title] = "User Was Mid-Edit Title"
        params[:note][:body]  = "Half-finished **markdown** the user typed"
        params[:note][:type]  = "draft"
        params[:note][:aliases] = "wip-one, wip-two"
        params[:note][:frontmatter][:tags] = "wip-tag-a, wip-tag-b"
        params
      end

      it "still responds 503 (we have not regressed the status)" do
        patch "/notes/#{note_id}", params: mid_edit_params
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders the editor form (not just the styled unavailable pane stub)" do
        # The editor's <form> element is the signal we are NOT in the
        # render_unavailable branch of the component.
        patch "/notes/#{note_id}", params: mid_edit_params
        expect(response.body).to match(%r{<form[^>]+action="/notes/#{Regexp.escape(note_id)}"})
      end

      it "preserves the user's typed title in the re-rendered editor" do
        patch "/notes/#{note_id}", params: mid_edit_params
        expect(response.body).to match(/name="note\[title\]"\s+value="User Was Mid-Edit Title"/)
      end

      it "preserves the user's typed body (raw markdown) in the re-rendered editor" do
        patch "/notes/#{note_id}", params: mid_edit_params
        # The raw markdown source must round-trip back into the editor so
        # the user can keep editing without losing their work.
        expect(response.body).to include("Half-finished **markdown** the user typed")
      end

      it "preserves the user's typed type in the re-rendered editor" do
        patch "/notes/#{note_id}", params: mid_edit_params
        expect(response.body).to match(/name="note\[type\]"\s+value="draft"/)
      end

      it "preserves the user's typed aliases in the re-rendered editor" do
        patch "/notes/#{note_id}", params: mid_edit_params
        expect(response.body).to match(/name="note\[aliases\]"\s+value="wip-one,\s*wip-two"/)
      end

      it "preserves the user's typed tags in the re-rendered editor" do
        patch "/notes/#{note_id}", params: mid_edit_params
        expect(response.body).to match(/name="note\[frontmatter\]\[tags\]"\s+value="wip-tag-a,\s*wip-tag-b"/)
      end

      it "renders the inline NOTE_UPDATE_FAILED_MSG so the user knows the save failed" do
        patch "/notes/#{note_id}", params: mid_edit_params
        expect(response.body).to include(NotesController::NOTE_UPDATE_FAILED_MSG)
      end

      it "does NOT render the SHOW-mode UNAVAILABLE_MSG (that would discard mid-edit content)" do
        # The SHOW path is allowed to render the styled unavailable pane,
        # but the UPDATE path must NOT — emitting that text on update is
        # a regression of the editor-preservation behaviour.
        patch "/notes/#{note_id}", params: mid_edit_params
        expect(response.body).not_to include(Notes::NotePaneComponent::UNAVAILABLE_MSG)
      end
    end

    # -------------------------------------------------------------------------
    # Brain returns 400 (validation) — preserve typing, surface error
    # -------------------------------------------------------------------------
    context "when Brain returns 400 (invalid_request / validation error)" do
      before do
        stub_brain_get_note(id: note_id, returning: returned_note, stub_list_projects: false)
        stub_brain_replace_note_validation_error(id: note_id, message: "title is required")
      end

      it "responds with 422 Unprocessable Entity (NOT a 5xx)" do
        # Validation errors are user-correctable input — render the editor
        # again so the user can fix it. 422 is the standard form re-render
        # status; 5xx would imply Bird is broken.
        patch "/notes/#{note_id}", params: base_form_params
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "preserves the user's typed title in the re-rendered editor (does not lose typing)" do
        params = base_form_params.deep_dup
        params[:note][:title] = "User Was Mid-Edit"
        patch "/notes/#{note_id}", params: params
        expect(response.body).to include("User Was Mid-Edit")
      end

      it "preserves the user's typed body in the re-rendered editor (does not lose typing)" do
        params = base_form_params.deep_dup
        params[:note][:body] = "Half-finished **markdown** the user typed"
        patch "/notes/#{note_id}", params: params
        # The raw markdown source must round-trip back into the textarea/
        # data-markdown-source attribute so the user can keep editing.
        expect(response.body).to include("Half-finished **markdown** the user typed")
      end

      it "preserves the user's typed aliases in the re-rendered editor" do
        # Without this, if `pending_note_from_params` drops the aliases key,
        # the user's edits silently disappear on validation rebound.
        params = base_form_params.deep_dup
        params[:note][:aliases] = "wip-one, wip-two"
        patch "/notes/#{note_id}", params: params
        expect(response.body).to match(/value="wip-one,\s*wip-two"/)
      end

      it "renders inside turbo-frame#note-pane so the form swap stays scoped to the right pane" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response.body).to match(%r{<turbo-frame[^>]+id="note-pane"})
      end

      it "renders an inline error message surfacing the Brain validation message" do
        patch "/notes/#{note_id}", params: base_form_params
        # The exact copy is up to GREEN, but at minimum the response must
        # surface the reason — either the Brain message verbatim or a
        # canonical "Save failed" alert. Assert on a stable substring.
        expect(response.body).to match(/title is required|Save failed|Could not save|Validation/i)
      end
    end

    # -------------------------------------------------------------------------
    # Happy path pins "omitted type means PUT-without-type".
    # If the user (or a non-JS client) sends a form WITHOUT note[type], Brain's
    # PUT handler defaults the type only when type is absent or "". Bird must
    # not poison that default by injecting an empty-string type into the PUT
    # body when the client never sent one.
    # -------------------------------------------------------------------------
    context "when the client submits a happy-path PATCH but omits note[type]" do
      before do
        stub_brain_get_note(id: note_id, returning: returned_note, stub_list_projects: false)
        stub_brain_replace_note(id: note_id, returning: returned_note)
      end

      # Method (not `let`) so this context doesn't trip RSpec/MultipleMemoizedHelpers.
      def params_without_type
        params = base_form_params.deep_dup
        params[:note].delete(:type)
        params
      end

      it "responds with 200 OK (the PUT still succeeds)" do
        patch "/notes/#{note_id}", params: params_without_type
        expect(response).to have_http_status(:ok)
      end

      it "issues a single PUT to Brain at /v1/notes/:id" do
        patch "/notes/#{note_id}", params: params_without_type
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z}).once
      end

      it "does NOT include a 'type' key in the PUT body when note[type] is absent" do
        # hash_excluding pins the negative: Brain receives no type field at all,
        # so its server-side default (DefaultNoteType) is what wins.
        patch "/notes/#{note_id}", params: params_without_type
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with { |req|
            payload = JSON.parse(req.body)
            !payload.key?("type")
          }
      end
    end

    # -------------------------------------------------------------------------
    # Empty `note[type]` is treated as nil.
    # The form may submit an empty string for type when the user clears the
    # field. The wire body to Brain must omit the type field entirely so
    # Brain's DefaultNoteType default is preserved (same contract as the
    # omitted-type case).
    # -------------------------------------------------------------------------
    context "when note[type] is sent but blank — same wire shape as a missing type" do
      before do
        stub_brain_get_note(id: note_id, returning: returned_note, stub_list_projects: false)
        stub_brain_replace_note(id: note_id, returning: returned_note)
      end

      # Methods (not `let`s) so this context doesn't trip RSpec/MultipleMemoizedHelpers.
      def params_with_type(value)
        params = base_form_params.deep_dup
        params[:note][:type] = value
        params
      end

      it "does NOT include a 'type' key in the PUT body when note[type] is empty string" do
        patch "/notes/#{note_id}", params: params_with_type("")
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with { |req|
            payload = JSON.parse(req.body)
            !payload.key?("type")
          }
      end

      it "does NOT include a 'type' key in the PUT body when note[type] is whitespace-only" do
        patch "/notes/#{note_id}", params: params_with_type("   ")
        expect(WebMock).to have_requested(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
          .with { |req|
            payload = JSON.parse(req.body)
            !payload.key?("type")
          }
      end
    end

    # -------------------------------------------------------------------------
    # Malformed `note` param must not 500.
    #
    # If a hostile/malformed client sends `note=foo` (a raw scalar) or
    # `note[]=foo` (an array), `params[:note]` is not a Hash. The current
    # implementation does `(params[:note] || ActionController::Parameters.new)`
    # then `.with_indifferent_access[:title]` — which crashes with
    # NoMethodError on a non-Hash, returning a 500. This must be defended:
    # treat any non-Hash `note` param as if `note` were absent (empty hash).
    # -------------------------------------------------------------------------
    context "when the `note` param is malformed (raw scalar / array) — must not 500" do
      # Brain stub: when params end up empty, BrainClient#replace_note still
      # gets called (with empty title/body); Brain returns 400 validation.
      # That's an acceptable outcome — what's NOT acceptable is a 500.
      # The success stub was removed: it was registered after the validation
      # stub and WebMock's last-stub-wins would shadow it, making the tests
      # pass for the wrong reason (200 from success stub rather than 422 from
      # validation rebound).
      before do
        stub_brain_get_note(id: note_id, returning: returned_note, stub_list_projects: false)
        stub_brain_replace_note_validation_error(id: note_id, message: "title is required")
      end

      it "does not return 500 when note is a raw scalar (note=foo)" do
        patch "/notes/#{note_id}", params: { note: "foo" }
        expect(response.status).to eq(422)
      end

      it "does not raise NoMethodError when note is a raw scalar (note=foo)" do
        # If `params[:note]` is "foo", the controller's
        # `note_params[:title]` call crashes with NoMethodError. Pin the
        # absence of that exception by exercising the request and
        # asserting no exception leaks via the integration session.
        expect {
          patch "/notes/#{note_id}", params: { note: "foo" }
        }.not_to raise_error
      end

      it "does not return 500 when note is an array (note[]=foo)" do
        patch "/notes/#{note_id}", params: { note: [ "foo" ] }
        expect(response.status).to eq(422)
      end
    end

    # -------------------------------------------------------------------------
    # pending_note_from_params must omit `type` when the client did not send one.
    #
    # On a 422 rerender, the editor is rebuilt from the user's just-submitted
    # params via pending_note_from_params. Today that helper writes
    # `"type" => note_params[:type].to_s` which silently writes "" whenever
    # type wasn't sent — squashing the distinction between "user cleared it"
    # and "user didn't touch it". The fix: omit the "type" key from the
    # pending-note hash entirely when the client didn't send it.
    #
    # We spy on the hash that the controller passes to NotePaneComponent.new
    # so the contract is asserted on the controller's *output to the view*,
    # not on the rendered HTML (the view collapses nil and "" to the same
    # rendered input value, so HTML alone can't see the bug).
    # -------------------------------------------------------------------------
    context "when the 422-bound submit omits note[type] — pending_note_from_params must drop the key" do
      before do
        stub_brain_get_note(id: note_id, returning: returned_note, stub_list_projects: false)
        stub_brain_replace_note_validation_error(id: note_id, message: "title is required")
      end

      # Method (not `let`) so this context doesn't trip RSpec/MultipleMemoizedHelpers.
      def params_without_type
        params = base_form_params.deep_dup
        params[:note].delete(:type)
        params
      end

      it "responds with 422 (not 500) when type is omitted from a 422-bound submit" do
        patch "/notes/#{note_id}", params: params_without_type
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "passes a note hash WITHOUT a 'type' key to NotePaneComponent when type was omitted" do
        # Spy: capture the keyword arguments handed to NotePaneComponent.new.
        # The pending_note hash must NOT carry a "type" key when the client
        # didn't send one (today's bug: it writes "type" => "").
        captured = nil
        allow(Notes::NotePaneComponent).to receive(:new).and_wrap_original do |original, **kwargs|
          captured = kwargs
          original.call(**kwargs)
        end

        patch "/notes/#{note_id}", params: params_without_type

        expect(captured).not_to be_nil, "NotePaneComponent.new was never called"
        note_hash = captured[:note]
        expect(note_hash).to be_a(Hash)
        expect(note_hash.key?("type")).to be(false),
          "expected pending-note hash to omit the 'type' key when the client did not send note[type], but got: #{note_hash.inspect}"
      end

      it "still passes the user's typed title and body to NotePaneComponent (other fields unaffected)" do
        # Sanity: only the `type` omission is the contract — title/body must
        # still round-trip so the user keeps their work.
        captured = nil
        allow(Notes::NotePaneComponent).to receive(:new).and_wrap_original do |original, **kwargs|
          captured = kwargs
          original.call(**kwargs)
        end

        params = params_without_type.deep_dup
        params[:note][:title] = "User Mid-Edit"
        params[:note][:body]  = "User mid-body"
        patch "/notes/#{note_id}", params: params

        expect(captured[:note]["title"]).to eq("User Mid-Edit")
        expect(captured[:note]["body"]).to eq("User mid-body")
      end

      it "renders the type input with empty value (no leaked default)" do
        patch "/notes/#{note_id}", params: params_without_type
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to match(/name="note\[type\]"\s+value=""/)
      end
    end

    # -------------------------------------------------------------------------
    # MissingSecret rescue — rendered by ApplicationController
    # -------------------------------------------------------------------------
    context "when Brain client is misconfigured (MissingSecret)" do
      before do
        allow(BrainClient).to receive(:new).and_raise(
          BrainClient::MissingSecret, "BIRD_BRAIN_SHARED_SECRET is unset"
        )
      end

      it "renders 503 Service Unavailable (not a redirect, mirroring #show)" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders the misconfigured message in the response body" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response.body).to include(ApplicationController::MISSING_SECRET_MSG)
      end
    end

    # -------------------------------------------------------------------------
    # BrainClient::TenantRequired must NOT escape as 500 on PATCH.
    #
    # `TenantRequired < ArgumentError` (NOT < UpstreamError); the update
    # action's rescue clause groups it with UpstreamError so a missing
    # current_tenant_id during PATCH doesn't surface as a Rails 500. The
    # rescue branch re-renders the editor at 503 with NOTE_UPDATE_FAILED_MSG
    # so the user keeps their work. Mirrors the show-action TenantRequired
    # context.
    # -------------------------------------------------------------------------
    context "when BrainClient raises TenantRequired" do
      before do
        instance = instance_double(BrainClient)
        allow(BrainClient).to receive(:new).and_return(instance)
        allow(instance).to receive(:get_note).and_return(
          returned_note.merge("tenant_id" => BrainStub::DEFAULT_TENANT_ID)
        )
        allow(instance).to receive(:replace_note).and_raise(
          BrainClient::TenantRequired,
          "tenant_id is required for this method — pass tenant_id: to BrainClient.new"
        )
      end

      it "does not return a 500 (must be rescued, not escape as ISE)" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response.status).not_to eq(500),
          "expected TenantRequired to be rescued, but got 500: #{response.body[0, 400]}"
      end

      it "responds with 503 Service Unavailable (matches the unavailable rescue branch)" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response).to have_http_status(:service_unavailable),
          "expected 503 from the TenantRequired rescue, got #{response.status}"
      end

      it "renders NOTE_UPDATE_FAILED_MSG inline so the user knows the save failed" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response.body).to include(NotesController::NOTE_UPDATE_FAILED_MSG),
          "expected the user-facing 'Save failed' message from the TenantRequired rescue branch"
      end

      it "preserves the user's typed body in the re-rendered editor (does not discard typing)" do
        params = base_form_params.deep_dup
        params[:note][:body] = "Mid-edit body the user typed"
        patch "/notes/#{note_id}", params: params
        expect(response.body).to include("Mid-edit body the user typed"),
          "expected the user's typed body to round-trip through the rescue branch's pending_note_from_params"
      end
    end

    # -------------------------------------------------------------------------
    # sauce-mihn: 412 version conflict — re-render editor with conflict message
    #
    # Brain returns 412 with code "version_conflict". The controller must rescue
    # BrainClient::VersionConflict (not yet defined) and re-render the editor
    # at 422 with a conflict message and the user's submitted values preserved.
    # RED failure: VersionConflict is uninitialized → 500; status is not 422.
    # -------------------------------------------------------------------------
    context "when Brain returns 412 version conflict (sauce-mihn)" do
      before do
        stub_brain_get_note(id: note_id, returning: returned_note, stub_list_projects: false)
        body = { "error" => "version conflict", "code" => "version_conflict" }.to_json
        WebMock.stub_request(:put, %r{/v1/notes/#{Regexp.escape(note_id)}\z})
               .with(headers: { "Authorization" => "Bearer test-secret" })
               .to_return(status: 412, body: body, headers: json_response_headers)
      end

      it "responds with 422 Unprocessable Entity (not 409, not 412, not 5xx)" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does not redirect" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response).not_to be_redirect
      end

      it "renders a human-readable conflict message in the response body" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response.body).to match(/conflict|edited by another|version/i)
      end

      it "preserves the user's submitted title in the re-rendered editor" do
        params = base_form_params.deep_dup
        params[:note][:title] = "My Mid-Edit Title"
        patch "/notes/#{note_id}", params: params
        expect(response.body).to include("My Mid-Edit Title")
      end

      it "preserves the user's submitted body in the re-rendered editor" do
        params = base_form_params.deep_dup
        params[:note][:body] = "Half-finished body the user typed"
        patch "/notes/#{note_id}", params: params
        expect(response.body).to include("Half-finished body the user typed")
      end

      # F48 — VersionConflict rescue calls pending_note.delete("version"),
      # so the re-rendered NotePaneComponent receives a note hash without a
      # version key. note_pane_component.rb only emits the note[version]
      # hidden input when version is an Integer > 0, so the form must
      # contain NO note[version] field at all on a 412 rebound. Resubmitting
      # without an If-Match header forces Brain to return current state on
      # the next attempt rather than tripping another version conflict.
      it "does NOT include any note[version] hidden input in the re-rendered form (version key was deleted)" do
        params = base_form_params.deep_dup
        params[:note][:version] = "1"
        patch "/notes/#{note_id}", params: params
        expect(response.body).not_to include('name="note[version]"')
      end
    end
  end

  # ---------------------------------------------------------------------------
  # TenantMismatch — Brain echoes a mismatched X-Finch-Resolved-Tenant header
  # (sauce-pc5f follow-up; /critique finding #1 on PR #135).
  #
  # After sauce-pc5f, BrainClient::TenantMismatch < StandardError (no longer
  # < UpstreamError). NotesController#show/#update/#destroy currently rescue
  # only `BrainClient::TenantRequired, BrainClient::UpstreamError` — so
  # TenantMismatch now falls through to ApplicationController#rescue_from,
  # which renders `plain: TENANT_MISMATCH_MSG, status: :service_unavailable`.
  #
  # That break is user-visible: NotesController serves turbo-frame#note-pane,
  # and plain text breaks the Turbo Frame swap. The action must instead
  # mirror its existing UpstreamError-degraded shape:
  #   - show:    503 + Notes::NotePaneComponent(unavailable: true) frame
  #   - update:  503 + editor re-render preserving the user's typing
  #   - destroy: 303 redirect back to /projects/:id?tab=notes + alert flash
  #
  # All three must also emit the structured ERROR log line including
  # `note=<id>` (extra to BrainClient::Telemetry.log_tenant_mismatch) so the
  # action surface is identifiable in logs — the rescue_from fallback today
  # logs only `account=` and `tenant=`.
  # ---------------------------------------------------------------------------
  describe "TenantMismatch — Brain echoes mismatched X-Finch-Resolved-Tenant" do
    let(:mismatched_tenant_id) { "00000000-0000-0000-0000-000000000099" }
    # Resolved at log-assert time so we pin the exact account_id minted by
    # `sign_in` (rather than the regex catch-all `account=.*`). Captures the
    # bug class where a stale ivar or `current_account` lookup returns nil and
    # the log line silently degrades to `account=`.
    let(:signed_in_account_id) { Account.find_by!(email: AuthHelpers::DEFAULT_EMAIL).id }
    let(:expected_tenant_id)   { BrainStub::DEFAULT_TENANT_ID }
    let(:note) do
      {
        "id"          => note_id,
        "project_id"  => project_id,
        "title"       => "Mismatched-Echo Title",
        "type"        => "spec",
        "body"        => "body bytes",
        "frontmatter" => {},
        "aliases"     => []
      }
    end

    # -------------------------------------------------------------------------
    # GET /notes/:id  — TenantMismatch on get_note
    # -------------------------------------------------------------------------
    describe "GET /notes/:id" do
      before do
        WebMock.stub_request(:get, "#{brain_base_url}/v1/notes/#{note_id}")
               .with(headers: brain_tenant_headers)
               .to_return(
                 status:  200,
                 body:    note.to_json,
                 headers: {
                   "Content-Type"            => "application/json",
                   "X-Finch-Resolved-Tenant" => mismatched_tenant_id
                 }
               )
      end

      it "responds with 503 Service Unavailable" do
        get "/notes/#{note_id}"
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders the styled unavailable pane inside turbo-frame#note-pane (NOT plain text)" do
        # The current rescue_from path renders `plain: TENANT_MISMATCH_MSG` —
        # no turbo-frame wrapper, which breaks the right-pane swap. Mirror the
        # existing UpstreamError branch instead.
        get "/notes/#{note_id}"
        expect(response.body).to include('id="note-pane"'),
          "expected turbo-frame#note-pane wrapper from Notes::NotePaneComponent(unavailable: true), got: #{response.body[0, 400]}"
        expect(response.body).to match(%r{<turbo-frame[^>]+id="note-pane"})
        expect(response.body).to match(/role="alert"/)
        expect(response.body).to include(Notes::NotePaneComponent::UNAVAILABLE_MSG)
        # Guard against future regressions where exception detail (e.g. the
        # bogus echoed tenant id) gets interpolated into the rendered pane —
        # leaking server-side identifiers to the browser-visible HTML.
        expect(response.body).not_to include(mismatched_tenant_id)
      end

      it "logs the structured TenantMismatch ERROR line pinning account, tenant, and note ids" do
        allow(Rails.logger).to receive(:error)
        get "/notes/#{note_id}"
        # Pin the actual values (not just `account=.*`) so the spec catches
        # an accidental `nil` interpolation (`account= tenant= note=`) or
        # a swap of the kwargs (account/tenant transposed). Anchored ` k=v `
        # boundaries (leading space, trailing space-or-eol) prevent a prefix
        # match leaking through (e.g. `tenant=abc...99` matching `tenant=abc`).
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\A\[BrainClient\] TenantMismatch:/)
            .and(a_string_matching(/ account=#{Regexp.escape(signed_in_account_id.to_s)}(?: |\z)/))
            .and(a_string_matching(/ tenant=#{Regexp.escape(expected_tenant_id)}(?: |\z)/))
            .and(a_string_matching(/ note=#{Regexp.escape(note_id)}(?: |\z)/))
        )
      end
    end

    # -------------------------------------------------------------------------
    # PATCH /notes/:id — TenantMismatch on replace_note.
    #
    # The action calls get_note first, then replace_note. We let get_note
    # succeed (matching echo) and have replace_note's response echo a
    # mismatched tenant so the failure is pinned to the PUT, not the GET.
    # -------------------------------------------------------------------------
    describe "PATCH /notes/:id" do
      let(:base_form_params) do
        {
          note: {
            title:       "Updated Title",
            body:        "Mid-edit **markdown** the user typed",
            type:        "spec",
            aliases:     "u1, u2",
            frontmatter: { tags: "alpha, beta" }
          }
        }
      end

      before do
        stub_brain_get_note(id: note_id, returning: note, stub_list_projects: false)
        WebMock.stub_request(:put, "#{brain_base_url}/v1/notes/#{note_id}")
               .with(headers: brain_tenant_headers)
               .to_return(
                 status:  200,
                 body:    note.to_json,
                 headers: {
                   "Content-Type"            => "application/json",
                   "X-Finch-Resolved-Tenant" => mismatched_tenant_id
                 }
               )
      end

      it "responds with 503 Service Unavailable" do
        patch "/notes/#{note_id}", params: base_form_params
        expect(response).to have_http_status(:service_unavailable)
      end

      it "renders the editor inside turbo-frame#note-pane (NOT plain text), preserving user's typing" do
        # Mirror the existing UpstreamError rescue branch in #update: rebuild
        # the editor from pending_note_from_params so the user keeps their
        # mid-edit work. Plain text from rescue_from discards everything.
        patch "/notes/#{note_id}", params: base_form_params
        expect(response.body).to match(%r{<turbo-frame[^>]+id="note-pane"}),
          "expected turbo-frame#note-pane wrapper from NotePaneComponent re-render, got: #{response.body[0, 400]}"
        expect(response.body).to match(%r{<form[^>]+action="/notes/#{Regexp.escape(note_id)}"})
        expect(response.body).to include("Mid-edit **markdown** the user typed")
        expect(response.body).to include(NotesController::NOTE_UPDATE_FAILED_MSG)
        # Guard against exception detail (the bogus echoed tenant id) being
        # interpolated into the editor re-render via error message or hidden
        # field — would leak server-side identifiers to the browser.
        expect(response.body).not_to include(mismatched_tenant_id)
      end

      it "logs the structured TenantMismatch ERROR line pinning account, tenant, and note ids" do
        allow(Rails.logger).to receive(:error)
        patch "/notes/#{note_id}", params: base_form_params
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\A\[BrainClient\] TenantMismatch:/)
            .and(a_string_matching(/ account=#{Regexp.escape(signed_in_account_id.to_s)}(?: |\z)/))
            .and(a_string_matching(/ tenant=#{Regexp.escape(expected_tenant_id)}(?: |\z)/))
            .and(a_string_matching(/ note=#{Regexp.escape(note_id)}(?: |\z)/))
        )
      end
    end

    # -------------------------------------------------------------------------
    # DELETE /notes/:id — TenantMismatch on delete_note.
    #
    # Brain returns 204 No Content on success; verify_tenant_echo! still runs
    # against response headers, so a mismatched echo on a 204 raises
    # TenantMismatch. The action's existing UpstreamError rescue redirects
    # back to /projects/:id?tab=notes with NOTE_DELETE_FAILED_MSG — mirror
    # that shape instead of falling through to plain-text rescue_from.
    # -------------------------------------------------------------------------
    describe "DELETE /notes/:id" do
      let(:project) { { "id" => project_id, "name" => "Parent Project" } }

      before do
        stub_brain_get_project(id: project_id, returning: project)
        WebMock.stub_request(:delete, "#{brain_base_url}/v1/notes/#{note_id}")
               .with(headers: brain_tenant_headers)
               .to_return(
                 status:  204,
                 body:    "",
                 headers: {
                   "Content-Type"            => "application/json",
                   "X-Finch-Resolved-Tenant" => mismatched_tenant_id
                 }
               )
      end

      it "redirects back to /projects/:id?tab=notes (303 See Other), NOT a plain-text 503" do
        # Current rescue_from path renders `plain: TENANT_MISMATCH_MSG` at
        # 503, which is wrong for destroy — destroy is a redirect-back action,
        # plain text would replace the whole page instead of returning the
        # user to the notes tab with a flash alert.
        delete "/notes/#{note_id}", params: { project_id: project_id }
        expect(response).to have_http_status(:see_other),
          "expected 303 See Other redirect from the TenantMismatch rescue branch, got #{response.status}: #{response.body[0, 200]}"
        expect(response).to redirect_to("/projects/#{project_id}?tab=notes")
      end

      it "sets the NOTE_DELETE_FAILED_MSG flash alert (matches the UpstreamError branch)" do
        delete "/notes/#{note_id}", params: { project_id: project_id }
        expect(flash[:alert]).to eq(NotesController::NOTE_DELETE_FAILED_MSG),
          "expected flash[:alert] = NOTE_DELETE_FAILED_MSG from the TenantMismatch rescue, got #{flash[:alert].inspect}"
      end

      it "logs the structured TenantMismatch ERROR line pinning account, tenant, and note ids" do
        allow(Rails.logger).to receive(:error)
        delete "/notes/#{note_id}", params: { project_id: project_id }
        expect(Rails.logger).to have_received(:error).with(
          a_string_matching(/\A\[BrainClient\] TenantMismatch:/)
            .and(a_string_matching(/ account=#{Regexp.escape(signed_in_account_id.to_s)}(?: |\z)/))
            .and(a_string_matching(/ tenant=#{Regexp.escape(expected_tenant_id)}(?: |\z)/))
            .and(a_string_matching(/ note=#{Regexp.escape(note_id)}(?: |\z)/))
        )
      end
    end
  end
end
