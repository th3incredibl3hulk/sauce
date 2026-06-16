# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Projects routing", type: :routing do
  it "routes GET /projects to projects#index" do
    expect(get: "/projects").to route_to(controller: "projects", action: "index")
  end

  it "routes POST /projects to projects#create" do
    expect(post: "/projects").to route_to(controller: "projects", action: "create")
  end

  it "routes GET /projects/:id to projects#show" do
    expect(get: "/projects/abc-123").to route_to(
      controller: "projects",
      action: "show",
      id: "abc-123"
    )
  end

  it "routes DELETE /projects/:id to projects#destroy" do
    expect(delete: "/projects/abc-123").to route_to(
      controller: "projects",
      action: "destroy",
      id: "abc-123"
    )
  end

  it "does NOT route PUT /projects/:id (only: restriction)" do
    expect(put: "/projects/abc-123").not_to be_routable
  end
end
