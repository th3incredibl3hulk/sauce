---
name: project_spec_locations
description: Where BrainClient project method specs live, stub helpers, and insertion patterns for new project verbs
type: project
---

All BrainClient specs are in a single file: `spec/services/brain_client_spec.rb`.
New project-verb describe blocks go after `#delete_project` and before `#list_notes`.

The shared context `"with brain client env"` sets `BIRD_BRAIN_SHARED_SECRET` and `FINCH_BRAIN_ADDR` via `around` with `ensure`. Include it in every new `describe` block for project/note methods.

`client_with_tenant` is a helper method defined at the top level of `RSpec.describe BrainClient do` — call it without `let`.

Stub helpers live in `spec/support/brain_stub.rb`. New PATCH stubs follow the same pattern as `stub_brain_delete_project*` — use `:patch` as the WebMock method symbol.

Request specs for `ProjectsController` are in `spec/requests/projects_spec.rb`. New describe blocks for new actions go after the corresponding verb's block. The `PATCH /projects/:id` block goes after `DELETE /projects/:id` and before `XSS escaping`.

**Why:** Routing 404 is the canonical RED failure for controller actions not yet routed. `PATCH /projects/:id` is not in routes until GREEN adds it — all routing-dependent specs will show 404.

**How to apply:** When verifying RED for controller specs, 404 responses for unrouted actions are the expected failure. Negative-assertion specs (does NOT redirect, does NOT contain) may pass against a 404 — this is acceptable; they become meaningful constraints in GREEN.
