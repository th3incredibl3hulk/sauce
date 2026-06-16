# Bird TDD Agent Memory

## Toolchain
- Language: Ruby 4.0.3 (pinned in `ship/mise.toml`; Bird's `.ruby-version` matches)
- Framework: Rails 8.1.3 + Phlex 2.4 views + Hotwire + Tailwind v4
- Test framework: RSpec (rspec-rails) — recently migrated from Minitest
- Test data: factory_bot_rails + faker
- Matchers: shoulda-matchers
- Coverage: simplecov (HTML + JSON to `coverage/`)
- Linter: rubocop with `rubocop-rails-omakase` + `rubocop-rspec` plugin (config: `.rubocop.yml`)
- Quality gate (CANONICAL): `bin/spec-quality` — emits stable JSON contract; agents parse it
- Mutation testing: NONE (intentional). Compensation: bird-tdd-refactor runs LLM-driven mutation-by-imagination pass.
- Graph script: `scripts/tdd-test-map.sh` (writes `test-map.json` at repo root)

## Project layout
```
app/controllers/   - thin Rails controllers
app/services/      - PORO service objects (one public verb per class)
app/views/         - Phlex view components (NOT ERB)
app/models/        - ActiveRecord models
app/misc/          - misc bootstrappers (e.g. rodauth_main.rb stub)
config/database.yml - Postgres, env-driven; bird_<env> database
db/migrate/        - strong_migrations-guarded migrations
lib/               - non-Rails Ruby
spec/              - RSpec suite (services/, models/, controllers/, views/, ...)
```

## Bird in the Finch architecture (load-bearing context)
- Bird is the **sole external surface** of Finch. All inbound traffic terminates here.
- Brain (Go engine) runs on loopback — Bird forwards via `BrainClient` with `BIRD_BRAIN_SHARED_SECRET`.
- Bird and Brain never share a database — `bird_*` and `brain` are separate logical DBs in the shared cluster (see ADR-003).
- Authoritative architecture: `docs/20260424-finch-architecture.md` §5
- Conventions ADR: `docs/adr/002-finch-conventions.md`

## Spec conventions (observed)
- Naming: `spec/<type>/<name>_spec.rb` mirrors `app/<type>/<name>.rb`
- Top-level: `RSpec.describe ClassName do ... end` — class form, not string form
- `describe` for methods (`describe "#initialize"`, `describe "MissingSecret"`)
- `context` for conditions (`context "when ENV is unset"`)
- `around` blocks (with `ensure`) preferred for ENV mutation; saves and restores cleanly
- `expect { ... }.to raise_error(SpecificClass)` — assertion is on exact error class
- `described_class` referenced inside the `describe` block
- One file currently exists: `spec/services/brain_client_spec.rb` — use as house-style template

## RuboCop deviations from omakase (in `.rubocop.yml`)
- `RSpec/ExampleLength` disabled — long examples idiomatic in RSpec
- `RSpec/MultipleExpectations` disabled
- `Metrics/BlockLength` excluded for `spec/**/*`
- `bin/spec-quality` excluded from rubocop entirely

## Quality-gate JSON contract (`bin/spec-quality`)
```json
{
  "specs":         { "passed": N, "failed": N, "pending": N },
  "rubocop_rspec": { "offenses": N, "files": ["path", ...] },
  "coverage":      { "line_pct": N.NN, "covered_lines": N, "total_lines": N },
  "verdict":       "pass" | "fail",
  "reasons":       ["human-readable failure reason"]
}
```
- Exit 0 on pass, 1 on fail
- Coverage floor: `SPEC_QUALITY_MIN_COVERAGE` env var (default 0)
- Currently: 1 spec file, 12 untested source files (cold start)

## Commands
- Test: `bundle exec rspec` or `make test`
- Quality gate: `bundle exec bin/spec-quality` or `make spec-quality`
- Lint: `bundle exec rubocop` (or `--only RSpec spec/` for spec-style only)
- DB migrate test env: `bin/rails db:migrate RAILS_ENV=test`
- Refresh test-map: `scripts/tdd-test-map.sh`

## Hooks
- `bird-tdd-red`: PreToolUse Edit/Write -> `scripts/tdd-guard-tests-only.sh` (only spec/ writable)
- `bird-tdd-green`: PreToolUse Edit/Write -> `scripts/tdd-guard-no-tests.sh` (spec/ blocked)
- `bird-tdd-refactor`: NO write guard (must edit both spec and impl); `bin/spec-quality` is the verify gate

## TDD cycle history
(populated by agents after each cycle: date, task, RED specs added, GREEN impl, REFACTOR mutations imagined / caught / missed, coverage delta, gate verdict)
