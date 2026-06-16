---
name: Remove tests must seed store directly to avoid vacuous pass
description: When testing that a mutation Remove method propagates to the store, seed the store directly (bypass AddNode/AddEdge/AddAction) before calling Remove — otherwise the test passes vacuously because the store was never written.
type: feedback
---

When writing "RemoveX_WritesToStore" tests, first call `fs.PutX(ctx, item)` directly AND also call `g.AddX(item)` (so the in-memory graph has a real entry to remove). Then call `g.RemoveX(...)` and assert the store is empty.

**Why:** If you only call `g.AddX` + `g.RemoveX` without pre-seeding the store, the test passes vacuously — AddX never writes to the store (that's the bug being tested), so RemoveX finds nothing in the store either, and "expect absence" trivially passes.

**How to apply:** Always two-phase seed Remove tests: `fs.PutX(ctx, item)` then `g.AddX(item)` before calling `g.RemoveX`. This ensures the test actually exercises store propagation.
