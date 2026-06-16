---
name: sauce-dk3 mutation-pass findings
description: Brain notes API mutation testing surfaced 3 coverage gaps; gremlins scored 100% on internal/api after fixes
type: project
---

After GREEN commit `084f69d` on `feature/sauce-dk3-notes-api`, the refactor agent ran an LLM-imagination mutation pass plus `gremlins unleash` and surfaced these gaps:

- `parseProjectIDFromPath` `|| id == uuid.Nil` had no test (only `parseNoteID`'s nil case did). Added `TestNotes_List_NilProjectUUIDRejected`.
- Self-link detection on the link handler was not pinned for case-different UUIDs (uppercase body vs lowercase URL). Added `TestNotes_Link_SelfLinkCaseInsensitive` to lock in `uuid.Parse` normalization.
- The DB-layer `NoteStore.Update` had no cross-tenant test — flipping the `p.tenant_id = $2` predicate would not be caught. Added `TestNoteStore_Update_CrossTenantReturnsNotFound`.
- Frontmatter parser had no test for "only frontmatter, empty body" or "closing fence at EOF (no trailing newline)". Both pinned.

Final scores: `internal/api/` gremlins 100% efficacy, `internal/frontmatter/` 70.6% (the lived mutations are internal-arithmetic boundary tweaks on the line-walk loop — low value to chase).

**Why:** This is the baseline going into wikilinks/search/openapi beads on the same surface — those beads will extend `validateText`, `parseProjectIDFromPath`, and the frontmatter parser, so the mutation gaps closed here protect against silent regressions during follow-up work.

**How to apply:** For follow-on work that touches the notes API, the existing test suite is now strong enough that a mutation regression should be a real bug. Don't soften the nil-UUID or cross-tenant-Update tests without checking the DB JOIN semantics first.
