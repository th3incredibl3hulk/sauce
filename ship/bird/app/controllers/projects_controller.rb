# frozen_string_literal: true

class ProjectsController < ApplicationController
  BRAIN_UNAVAILABLE_MSG  = "Brain is currently unavailable. Please try again later."
  BRAIN_REJECTED_MSG     = "Brain rejected the request: please try again or contact an operator."
  BRAIN_UPSTREAM_ERR_MSG = "Brain is currently unavailable. Please try again or contact an operator."
  BRAIN_DELETE_FAILED_MSG   = "Could not delete project — Brain is currently unavailable. Try again."
  BRAIN_UPDATE_FAILED_MSG   = "Could not update project — an error occurred. Please try again."
  BRAIN_MCP_UNAVAILABLE_MSG = "MCP server config unavailable. Please try again."

  TAB_WHITELIST      = %w[notes source_docs search graph overlays mcp mcp_logs].freeze
  DEFAULT_TAB        = "source_docs"
  # Mirrors the JS typeahead `data-search-typeahead-min-length-value` attribute
  # (currently 2). Server-side guard must match so a direct URL ?q=a bypasses
  # the client-side gate but still doesn't hit Brain.
  MIN_SEARCH_LENGTH  = 2
  private_constant :MIN_SEARCH_LENGTH

  # Result of a notes-panel fetch. `unavailable` is true when Brain is down or
  # otherwise can't serve the request; the panel renders an inline alert
  # instead of the file tree in that case.
  NotesPanelResult = Data.define(:notes, :unavailable)
  private_constant :NotesPanelResult

  # Result of a search-panel fetch. `query` is the (possibly blank) search
  # term echoed back to the form; `results` is the array of result hashes
  # from Brain; `unavailable` is true when Brain rejected or refused the
  # search call so the panel can render an inline alert.
  SearchPanelResult = Data.define(:query, :results, :unavailable)
  private_constant :SearchPanelResult

  GraphSearchPanelResult = Data.define(:query, :results, :unavailable)
  private_constant :GraphSearchPanelResult

  McpPanelResult = Data.define(:servers, :unavailable)
  private_constant :McpPanelResult

  OverlaysPanelResult = Data.define(:ontologies, :unavailable)
  private_constant :OverlaysPanelResult

  def index
    authorize! BrainResource::Project, to: :index?, with: ProjectPolicy
    render_index(projects: brain_client.list_projects.fetch("projects", []))
  rescue BrainClient::TenantRequired, BrainClient::UpstreamError # TenantRequired (< ArgumentError) is not a subclass of UpstreamError — rescue both.
    render_index(projects: [], alert: BRAIN_UNAVAILABLE_MSG)
  end

  def create
    authorize! BrainResource::Project, to: :create?, with: ProjectPolicy
    created = brain_client.create_project(
      name:        project_params[:name],
      description: project_params[:use_case],
      use_case:    project_params[:use_case]
    )
    redirect_to project_path(created["id"]), notice: "Project created successfully.", status: :see_other
  rescue BrainClient::Conflict => e
    Rails.logger.info("[ProjectsController] Brain duplicate name on create: #{e.message}")
    render_index_with_dialog_error(
      form_name:     project_params[:name],
      form_use_case: project_params[:use_case],
      alert:         "A project named \"#{project_params[:name]}\" already exists.",
      status:        :unprocessable_content
    )
  rescue BrainClient::ValidationError => e
    Rails.logger.warn("[ProjectsController] Brain validation error: #{e.message}")
    render_index_with_dialog_error(
      form_name:     project_params[:name],
      form_use_case: project_params[:use_case],
      alert:         BRAIN_REJECTED_MSG,
      status:        :unprocessable_content
    )
  rescue BrainClient::TenantMismatch => e
    log_tenant_mismatch(e)
    render_index_with_alert(alert: BRAIN_UPSTREAM_ERR_MSG, status: :service_unavailable)
  rescue BrainClient::TenantRequired, BrainClient::UpstreamError => e # TenantRequired (< ArgumentError) is not a subclass of UpstreamError — rescue both.
    Rails.logger.warn("[ProjectsController] Brain upstream/auth error: #{e.message}")
    render_index_with_alert(alert: BRAIN_UPSTREAM_ERR_MSG, status: :service_unavailable)
  end

  def show
    authorize! BrainResource::Project, to: :show?, with: ProjectPolicy
    @project   = brain_client.get_project(params[:id])
    authorize! BrainResource::Project.new(id: @project["id"], tenant_id: @project["tenant_id"]), to: :show?
    active_tab = resolve_active_tab(params[:tab])

    if request.headers["Turbo-Frame"] == "overlay-schema"
      all_ontologies = fetch_ontologies || []
      selected_overlay = resolve_selected_overlay(all_ontologies, params[:overlay])
      overlay_to_show = selected_overlay || all_ontologies.first
      if overlay_to_show
        html = render_to_string(Tabs::OverlaySchemaComponent.new(ontology: overlay_to_show), layout: false)
        render html: helpers.turbo_frame_tag("overlay-schema") { html.html_safe }, layout: false
      else
        render html: helpers.turbo_frame_tag("overlay-schema") { "" }, layout: false
      end
      return
    end

    panel      = fetch_notes_for_panel(@project["id"], active_tab)
    search       = fetch_search_for_panel(@project["id"], active_tab, params[:q])
    graph_search = fetch_graph_search_for_panel(@project["id"], active_tab, params[:q])
    mcp          = fetch_mcp_for_panel(@project["id"])
    edges        = fetch_edges_for_project(@project["id"])
    selected     = fetch_selected_note(params[:note], @project["id"])

    if request.headers["Turbo-Frame"] == Tabs::SearchResultsFrameComponent::FRAME_ID
      entity_type = params[:entity_type].to_s.strip.presence
      domain      = params[:domain].to_s.strip.presence
      frame_note_paths = Notes::NotePath.map_for(panel.notes)

      if (entity_type || domain) && search.query.blank?
        filtered = notes_matching_filters(panel.notes, entity_type: entity_type, domain: domain)
        label = [ entity_type, domain ].compact.join(" / ")
        render Tabs::SearchResultsFrameComponent.new(
          project_id:        @project["id"],
          query:             "",
          results:           filtered,
          unavailable:       false,
          note_paths:        frame_note_paths,
          entity_type_label: label
        )
      else
        render Tabs::SearchResultsFrameComponent.new(
          project_id:  @project["id"],
          query:       search.query,
          results:     search.results,
          unavailable: search.unavailable,
          note_paths:  frame_note_paths
        )
      end
      return
    end

    if request.headers["Turbo-Frame"] == Tabs::GraphSearchResultsFrameComponent::FRAME_ID
      render Tabs::GraphSearchResultsFrameComponent.new(
        query:       graph_search.query,
        results:     graph_search.results,
        unavailable: graph_search.unavailable
      )
      return
    end

    batch_skips = fetch_upload_batch_skips(@project["id"], params[:batch])

    all_ontologies = fetch_ontologies
    ontologies_unavailable = all_ontologies.nil?
    all_ontologies ||= []

    note_paths = Notes::NotePath.map_for(panel.notes)
    applied_overlays = detect_applied_overlays(panel.notes)
    active_overlays = resolve_active_overlays(applied_overlays)
    active_entity_types = active_entity_types_from(all_ontologies, active_overlays)
    selected_overlay = resolve_selected_overlay(all_ontologies, params[:overlay])

    entity_type_filter = params[:entity_type].to_s.strip.presence
    domain_filter      = params[:domain].to_s.strip.presence

    search_results = search.results
    if (entity_type_filter || domain_filter) && search.query.blank?
      search_results = notes_matching_filters(panel.notes, entity_type: entity_type_filter, domain: domain_filter)
    end

    render ProjectShowView.new(
      project:             @project,
      active_tab:          active_tab,
      flash_notice:        flash[:notice],
      flash_alert:         flash[:alert],
      notes:               panel.notes,
      notes_unavailable:   panel.unavailable,
      search_query:        search.query,
      search_results:      search_results,
      search_unavailable:  search.unavailable,
      graph_query:         graph_search.query,
      graph_results:       graph_search.results,
      graph_unavailable:   graph_search.unavailable,
      selected_note:       selected,
      note_paths:          note_paths,
      upload_batch_skips:  batch_skips,
      mcp_servers:         mcp.servers,
      mcp_unavailable:     mcp.unavailable,
      entity_type_filter:  entity_type_filter,
      domain_filter:       domain_filter,
      edges:               edges,
      ontologies:             all_ontologies,
      ontologies_unavailable: ontologies_unavailable,
      selected_overlay:       selected_overlay,
      applied_overlays:       applied_overlays,
      active_overlays:        active_overlays,
      active_entity_types:    active_entity_types
    )
  rescue BrainClient::NotFound
    render_index_with_notice(notice: "Project no longer exists.", status: :ok)
  rescue BrainClient::TenantMismatch => e
    log_tenant_mismatch(e, project: params[:id])
    render_index_with_alert(alert: BRAIN_UNAVAILABLE_MSG, status: :service_unavailable)
  rescue BrainClient::TenantRequired, BrainClient::UpstreamError # TenantRequired (< ArgumentError) is not a subclass of UpstreamError — rescue both.
    render_index_with_alert(alert: BRAIN_UNAVAILABLE_MSG, status: :service_unavailable)
  end

  # Always fetches notes for the panel regardless of which tab is active.
  # The Notes panel is always present in the DOM (just visually hidden when
  # another tab is active), so its data must always be populated to avoid an
  # empty panel when the user clicks "Notes" after loading on a different tab.
  # Returns a NotesPanelResult. BrainClient::UpstreamError (and its NotFound
  # subclass — e.g. project deleted between get_project and list_notes) is
  # treated as "unavailable" so the project page still renders with an inline
  # alert rather than escaping as a 5xx. MissingSecret is NOT caught here —
  # it bubbles to ApplicationController which renders the misconfigured 503
  # directly. Any future BrainClient error not extending UpstreamError will
  # escape this rescue by design.
  def fetch_mcp_for_panel(project_id)
    payload = brain_client.list_mcp_servers(project_id)
    servers = payload.is_a?(Hash) ? Array(payload["servers"]) : Array(payload)
    McpPanelResult.new(servers: servers, unavailable: false)
  rescue BrainClient::TenantMismatch => e
    log_tenant_mismatch(e, project: project_id)
    McpPanelResult.new(servers: [], unavailable: true)
  rescue BrainClient::TenantRequired, BrainClient::UpstreamError # TenantRequired (< ArgumentError) is not a subclass of UpstreamError — rescue both.
    McpPanelResult.new(servers: [], unavailable: true)
  end

  def fetch_ontologies
    list = brain_client.list_ontologies
    summaries = list.is_a?(Hash) ? Array(list["ontologies"]) : []
    summaries
      .reject { |s| s["entity_type_count"].to_i.zero? && s["edge_type_count"].to_i.zero? }
      .map do |s|
        detail = brain_client.get_ontology(s["name"])
        detail.is_a?(Hash) ? detail : s
      end
  rescue BrainClient::UpstreamError
    nil
  end

  def active_entity_types_from(ontologies, active_overlay_names)
    ontologies
      .select { |o| active_overlay_names.include?(o["name"].to_s) }
      .flat_map { |o| Array(o["entity_types"]).map { |et| et["name"].to_s } }
      .to_set
  end

  def resolve_active_overlays(applied_overlays)
    stored = session[:active_overlays]
    unless stored.is_a?(Array)
      session[:active_overlays] = applied_overlays.to_a
      return applied_overlays
    end

    result = Set.new(stored) & applied_overlays
    if result.empty? && applied_overlays.any?
      session[:active_overlays] = applied_overlays.to_a
      return applied_overlays
    end
    result
  end

  def detect_applied_overlays(notes)
    notes
      .select { |n| n["type"] == Ontology::CONCEPT_NOTE }
      .map { |n| n.dig("frontmatter", "overlay").to_s.presence || Ontology::DEFAULT_OVERLAY }
      .to_set
  end

  def resolve_selected_overlay(ontologies, raw_name)
    name = raw_name.to_s.strip
    return nil if ontologies.empty?
    return ontologies.find { |o| o["name"] == name } if name.present?

    nil
  end

  def fetch_edges_for_project(project_id)
    payload = brain_client.list_edges(project_id)
    payload.is_a?(Hash) ? Array(payload["edges"]) : Array(payload)
  rescue BrainClient::UpstreamError
    []
  end

  def fetch_notes_for_panel(project_id, _active_tab)
    payload = brain_client.list_notes(project_id)
    notes = payload.is_a?(Hash) ? Array(payload["notes"]) : Array(payload)
    NotesPanelResult.new(notes: notes, unavailable: false)
  rescue BrainClient::TenantMismatch => e
    log_tenant_mismatch(e, project: project_id)
    NotesPanelResult.new(notes: [], unavailable: true)
  rescue BrainClient::TenantRequired, BrainClient::UpstreamError # TenantRequired (< ArgumentError) is not a subclass of UpstreamError — rescue both.
    NotesPanelResult.new(notes: [], unavailable: true)
  end

  # Fetches search results for the search panel only when:
  #   - the search tab is the active tab, AND
  #   - q is present and non-whitespace
  # Returns a SearchPanelResult. ValidationError and UpstreamError both
  # collapse to "unavailable: true" — the panel renders an inline alert
  # rather than escaping as a 5xx so the rest of the project page stays
  # usable.
  # Fetches the note targeted by the ?note=:id URL parameter. The shared
  # note-pane uses this to preload the editor on direct page loads (refresh,
  # browser-back, deep-link) — without it, the user would see the empty
  # placeholder until a tree click swaps the frame. NotFound and UpstreamError
  # both collapse to nil so a stale note id (just-deleted, transient outage)
  # degrades to the empty pane rather than 5xx-ing the project page.
  # project_id is required to prevent cross-project note leakage: Brain's
  # get_note endpoint is tenant-scoped but NOT project-scoped, so a ?note=
  # param from another project in the same tenant would otherwise render in
  # this project's viewer. The check collapses the note to nil on mismatch so
  # the pane shows the empty state with no status-code signal leak.
  def fetch_selected_note(raw_id, project_id)
    id = raw_id.to_s
    return nil if id.empty?
    note = brain_client.get_note(id)
    return nil unless note["project_id"] == project_id
    note
  rescue BrainClient::TenantMismatch => e
    log_tenant_mismatch(e, project: project_id)
    nil
  rescue BrainClient::NotFound, BrainClient::UpstreamError, BrainClient::ValidationError
    nil
  end

  def fetch_search_for_panel(project_id, active_tab, raw_query)
    query = raw_query.to_s
    return SearchPanelResult.new(query: query, results: [], unavailable: false) unless active_tab == "search"
    return SearchPanelResult.new(query: query, results: [], unavailable: false) if query.strip.length < MIN_SEARCH_LENGTH
    payload = brain_client.search(project_id, q: query)
    results = payload.is_a?(Hash) ? Array(payload["results"]) : Array(payload)
    SearchPanelResult.new(query: query, results: results, unavailable: false)
  rescue BrainClient::TenantMismatch => e
    log_tenant_mismatch(e, project: project_id)
    SearchPanelResult.new(query: query, results: [], unavailable: true)
  rescue BrainClient::ValidationError, BrainClient::TenantRequired, BrainClient::UpstreamError # TenantRequired (< ArgumentError) is not a subclass of UpstreamError — rescue both.
    SearchPanelResult.new(query: query, results: [], unavailable: true)
  end

  def fetch_graph_search_for_panel(project_id, active_tab, raw_query)
    query = raw_query.to_s
    return GraphSearchPanelResult.new(query: query, results: [], unavailable: false) unless active_tab == "graph"
    return GraphSearchPanelResult.new(query: query, results: [], unavailable: false) if query.strip.length < MIN_SEARCH_LENGTH
    payload = brain_client.search(project_id, q: query)
    results = payload.is_a?(Hash) ? Array(payload["results"]) : Array(payload)
    GraphSearchPanelResult.new(query: query, results: results, unavailable: false)
  rescue BrainClient::ValidationError, BrainClient::UpstreamError
    GraphSearchPanelResult.new(query: query, results: [], unavailable: true)
  end

  def destroy
    # Phase-0 destroy posture: tenant scoping enforced by Brain's X-Finch-Tenant
    # header, not by a Ruby-side instance authorize (cf. show/update). If Brain
    # trust softens, switch to fetch-then-authorize-then-delete. See ADR-005.
    authorize! BrainResource::Project, to: :destroy?, with: ProjectPolicy
    brain_client.delete_project(params[:id])
    redirect_to projects_path, notice: "Project deleted.", status: :see_other
  rescue BrainClient::NotFound
    redirect_to projects_path, notice: "Project no longer exists.", status: :see_other
  rescue BrainClient::TenantMismatch => e
    log_tenant_mismatch(e, project: params[:id])
    render_index_with_alert(alert: BRAIN_DELETE_FAILED_MSG, status: :service_unavailable)
  rescue BrainClient::TenantRequired, BrainClient::UpstreamError => e # TenantRequired (< ArgumentError) is not a subclass of UpstreamError — rescue both.
    Rails.logger.warn("[ProjectsController] Brain upstream/auth error on destroy: #{e.message}")
    render_index_with_alert(alert: BRAIN_DELETE_FAILED_MSG, status: :service_unavailable)
  end

  def update
    authorize! BrainResource::Project, to: :update?, with: ProjectPolicy
    if project_params.empty?
      render_show_with_alert(id: params[:id], alert: "Please update at least one field.", status: :unprocessable_content)
      return
    end
    @project = brain_client.update_project(
      params[:id],
      name:        project_params[:name],
      description: project_params[:description]
    )
    redirect_to project_path(@project["id"]), notice: "Project updated."
  rescue BrainClient::NotFound
    redirect_to projects_path, notice: "Project no longer exists."
  rescue BrainClient::ValidationError => e
    Rails.logger.warn("[ProjectsController] Brain validation error on update: #{e.message}")
    render_show_with_alert(id: params[:id], alert: BRAIN_UPDATE_FAILED_MSG, status: :unprocessable_content)
  rescue BrainClient::Conflict => e
    Rails.logger.info("[ProjectsController] Brain duplicate name on update: #{e.message}")
    render_show_with_alert(
      id: params[:id],
      alert: "A project named \"#{project_params[:name]}\" already exists.",
      status: :unprocessable_content
    )
  rescue BrainClient::UpstreamError => e
    Rails.logger.warn("[ProjectsController] Brain upstream error on update: #{e.message}")
    render_index_with_alert(alert: BRAIN_UNAVAILABLE_MSG, status: :service_unavailable)
  end

  def toggle_overlay
    authorize! BrainResource::Project, to: :update?, with: ProjectPolicy
    name = params[:overlay].to_s.strip
    active = Set.new(Array(session[:active_overlays]))

    if active.include?(name)
      active.delete(name)
    else
      active.add(name)
    end

    session[:active_overlays] = active.to_a
    redirect_to project_path(params[:project_id], tab: "overlays")
  end

  def apply_overlay
    authorize! BrainResource::Project, to: :update?, with: ProjectPolicy
    name = params[:overlay].to_s.strip
    project_id = params[:project_id]

    ApplyOverlayJob.perform_later(project_id, name, tenant_id: current_tenant_id)
    redirect_to project_path(project_id, tab: "overlays"),
                notice: "Applying #{name} overlay — extraction in progress."
  end

  private

  def notes_matching_filters(notes, entity_type: nil, domain: nil)
    notes
      .select do |n|
        next false if entity_type && n.dig("frontmatter", "entityType").to_s != entity_type
        next false if domain && n.dig("frontmatter", "domain").to_s.strip.downcase != domain
        true
      end
      .map do |n|
        {
          "note_id" => n["id"],
          "title"   => n["title"].to_s,
          "score"   => nil,
          "snippet" => n.dig("frontmatter", "definition").to_s.presence || n["body"].to_s.truncate(200)
        }
      end
  end

  UUID_PATTERN = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
  private_constant :UUID_PATTERN

  # Returns a hash of { skip_reason => count } for skipped SourceDocuments
  # belonging to the given batch, or nil when no ?batch param is present or
  # when the value is not a well-formed UUID (prevents PG type-cast errors).
  #
  # TODO: Add a composite index on (upload_batch_id, status) to
  # speed up this GROUP BY query at scale — deferred to a separate migration.
  def fetch_upload_batch_skips(project_id, raw_batch)
    batch_id = raw_batch.to_s
    return nil if batch_id.empty?
    return nil unless batch_id.match?(UUID_PATTERN)

    SourceDocument
      .live
      .where(project_id: project_id, tenant_id: current_tenant_id,
             upload_batch_id: batch_id, status: :skipped)
      .group(:skip_reason)
      .count
  end

  def resolve_active_tab(raw)
    tab = raw.to_s
    TAB_WHITELIST.include?(tab) ? tab : DEFAULT_TAB
  end

  # Returns a sparse hash containing ONLY the fields the user actually
  # submitted. Absent fields are omitted entirely (NOT coerced to "") so
  # partial PATCH updates do not overwrite untouched columns on Brain.
  # Strong Parameters' `.permit` already drops keys not present in the
  # input, so `.to_h.symbolize_keys` preserves that sparsity natively.
  # Callers that need a string value for a present-but-missing field
  # (e.g. the create / re-render dialog paths, where `nil` and `""` both
  # mean "user submitted blank") must coerce explicitly via `.to_s`.
  def project_params
    raw = params[:project]
    return {} unless raw.is_a?(ActionController::Parameters)
    raw.permit(:name, :use_case, :description).to_h.symbolize_keys
  end

  def render_index(projects:, alert: nil, status: :ok)
    # Fall back to flash[:alert] so redirects-with-alert (e.g. cross-tenant
    # 404 from ApplicationController) surface correctly on the projects page.
    render ProjectsIndexView.new(projects: projects, flash_alert: alert || flash[:alert], flash_notice: flash[:notice]),
           status: status
  end

  def render_index_with_notice(notice:, status: :ok)
    projects = safe_list_projects
    render ProjectsIndexView.new(projects: projects, flash_alert: nil, flash_notice: notice),
           status: status
  end

  def render_index_with_alert(alert:, status: :unprocessable_content)
    projects = safe_list_projects
    render ProjectsIndexView.new(projects: projects, flash_alert: alert, flash_notice: flash[:notice]),
           status: status
  end

  # Renders the projects index page with the New-Project dialog re-opened
  # server-side, the user's typed values preserved, and the alert visible
  # inside the dialog. Used on the BrainClient::ValidationError 422 path so
  # the page chrome (header, list, "+ New Project" CTA) survives the error
  # and the user can fix the form or cancel without losing context.
  def render_index_with_dialog_error(form_name:, form_use_case: nil, alert:, status: :unprocessable_content)
    projects = safe_list_projects
    render ProjectsIndexView.new(
      projects:             projects,
      flash_alert:          nil,
      flash_notice:         flash[:notice],
      dialog_open:          true,
      dialog_alert:         alert,
      dialog_form_name:     form_name,
      dialog_form_use_case: form_use_case
    ), status: status
  end

  def safe_list_projects
    brain_client.list_projects.fetch("projects", [])
  rescue BrainClient::TenantRequired, BrainClient::UpstreamError, BrainClient::MissingSecret, BrainClient::TenantMismatch # TenantRequired (< ArgumentError) is not a subclass of UpstreamError — rescue both.
    []
  end

  # Re-renders the project show page with an inline alert when a mutating
  # action (e.g. update) fails. Re-fetches the project so the view has
  # current data; degrades to the index page on any upstream error fetching it.
  #
  # Skips list_notes (and the equivalent search fan-out) — the re-render
  # exists to surface the validation alert against the project form, and a
  # Brain failure on a notes round-trip during this already-degraded path
  # only compounds the problem (extra timeout window per failed PATCH). The
  # notes panel renders empty in this state; users re-load the page or
  # navigate to recover full data. (TC-RenderShowPerformance / F30)
  def render_show_with_alert(id:, alert:, status:)
    project = brain_client.get_project(id)
    active_tab = resolve_active_tab(nil)
    render ProjectShowView.new(
      project:            project,
      active_tab:         active_tab,
      flash_notice:       nil,
      flash_alert:        alert,
      notes:              [],
      notes_unavailable:  true,
      search_query:       "",
      search_results:     [],
      search_unavailable: false,
      graph_query:        "",
      graph_results:      [],
      graph_unavailable:  false,
      selected_note:      nil,
      note_paths:         {},
      upload_batch_skips: nil
    ), status: status
  rescue BrainClient::NotFound, BrainClient::UpstreamError
    render_index_with_alert(alert: BRAIN_UNAVAILABLE_MSG, status: status)
  end

  def brain_client
    @brain_client ||= BrainClient.new(tenant_id: current_tenant_id)
  end

  # Wraps BrainClient::Telemetry.log_tenant_mismatch with the controller's
  # ambient account/tenant context. Pass `project:` at call sites that have
  # a project id available (every rescue except #create, which has not yet
  # minted one). Keeps the 7 TenantMismatch rescues in this controller to
  # a single line each.
  def log_tenant_mismatch(error, project: nil)
    BrainClient::Telemetry.log_tenant_mismatch(
      error:   error,
      account: current_account&.id,
      tenant:  current_account&.tenant_id,
      **(project ? { project: project } : {})
    )
  end
end
