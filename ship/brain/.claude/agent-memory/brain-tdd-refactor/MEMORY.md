# Brain TDD Refactor Agent Memory

- [feedback_validate_text_dry.md](feedback_validate_text_dry.md) — `validateText` helper is the canonical UTF-8/null-byte/rune-cap check; reuse in any new handler before adding a one-off
- [project_dk3_mutation_findings.md](project_dk3_mutation_findings.md) — sauce-dk3 refactor mutation pass results (frontmatter 70%, api 100%)
- [project_optimistic_concurrency_for_update.md](project_optimistic_concurrency_for_update.md) — Versioned NoteStore.Update needs SELECT … FOR UPDATE OF n; bare SELECT in a tx doesn't lock under READ COMMITTED
