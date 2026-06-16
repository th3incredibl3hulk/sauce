---
name: NoteStore.Update version check uses SELECT FOR UPDATE
description: The two-step optimistic-concurrency Update path locks the notes row with FOR UPDATE OF n to close a stale-read race
type: project
---

`internal/db/notes.go::NoteStore.Update` has two paths: `in.Version == 0` is a single direct UPDATE; `in.Version != 0` is a transaction with a SELECT-then-UPDATE.

The SELECT step uses `FOR UPDATE OF n` so that two concurrent versioned Updates on the same note serialize behind each other. Without the row lock, both transactions could read the same `version=N` under READ COMMITTED, both pass the application-side version check, then both update — silently bypassing the optimistic-concurrency guarantee.

**Why:** First implementation by the GREEN agent omitted FOR UPDATE. The check + update + commit pattern looked correct serially but was broken under concurrency. Caught during refactor pass for sauce-mihn (notes version + If-Match + 412).

**How to apply:** When adding any read-then-write transaction in db/notes.go (or db/projects.go for analogous CAS patterns), the SELECT must use `FOR UPDATE` (or `FOR UPDATE OF tablealias` for joined queries) to lock the row for the duration of the transaction. Bare SELECT inside a transaction does NOT lock under READ COMMITTED.
