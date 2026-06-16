---
name: feedback_controller_stub_pattern
description: How to stub Brain 4xx errors in controller request specs when the controller doesn't yet pass the triggering header
type: feedback
---

For controller specs that exercise a new error path (e.g. 412 version conflict), use a broad WebMock stub that matches by method + URL regex + auth headers only — do NOT constrain on headers like `If-Match` that the controller doesn't pass yet. The stub must fire for the current implementation so the wrong rescue (or lack of rescue) produces the RED failure.

**Why:** The `stub_brain_replace_note_version_conflict(if_match:)` stub in `BrainStub` constrains on `If-Match` header. The controller doesn't pass that header yet, so the stub won't match, causing a WebMock "unregistered request" error instead of the intended wrong-status RED failure. The controller spec tests the rescue branch, not the If-Match wire contract.

**How to apply:** For controller specs, inline a `WebMock.stub_request` with only auth headers. The `BrainStub` named helpers are the right choice for service-layer specs (which test exact headers). Controller specs need a stub that fires regardless of optional request headers not yet forwarded.
