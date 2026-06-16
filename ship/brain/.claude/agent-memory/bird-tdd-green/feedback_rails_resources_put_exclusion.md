---
name: rails_resources_put_exclusion
description: Adding update to resources :projects also adds PUT; use explicit patch route to exclude PUT
type: feedback
---

`resources :projects, only: %i[... update]` adds BOTH PATCH and PUT for the update action. The Bird routing spec explicitly asserts that PUT /projects/:id is NOT routable.

**Why:** Bird's projects update action is PATCH-only by design. Adding PUT would be a security/API surface concern.

**How to apply:** When adding update to Bird's projects resource, use `resources :projects, only: %i[index create show destroy]` (without update) then add `patch "/projects/:id", to: "projects#update", as: nil` separately to get PATCH-only routing.
