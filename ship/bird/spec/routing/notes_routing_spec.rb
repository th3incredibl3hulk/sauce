# frozen_string_literal: true

# NotesController routing spec.
require "rails_helper"

RSpec.describe "Notes routing", type: :routing do
  let(:note_id) { "note-aaa-111" }

  it "routes GET /notes/:id to notes#show" do
    expect(get: "/notes/#{note_id}").to route_to(controller: "notes", action: "show", id: note_id)
  end

  it "routes DELETE /notes/:id to notes#destroy" do
    expect(delete: "/notes/#{note_id}").to route_to(controller: "notes", action: "destroy", id: note_id)
  end

  # ---------------------------------------------------------------------------
  # PATCH /notes/:id → notes#update for the click-to-edit save flow.
  # PUT must also route — Rails accepts both for the `update` action so legacy
  # clients/tests using PUT keep working.
  # ---------------------------------------------------------------------------
  it "routes PATCH /notes/:id to notes#update" do
    expect(patch: "/notes/#{note_id}").to route_to(
      controller: "notes",
      action: "update",
      id: note_id
    )
  end

  it "routes PUT /notes/:id to notes#update" do
    expect(put: "/notes/#{note_id}").to route_to(
      controller: "notes",
      action: "update",
      id: note_id
    )
  end
end
