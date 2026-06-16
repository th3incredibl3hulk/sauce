# Spike: Prose reviewer output + Haiku NDJSON extraction (sauce-bs2)

**Date:** 2026-04-21
**Branch:** `tooling/pr-review-improvements`
**Status:** Closed — hypothesis disproven
**Target PR:** #49 (eradicate-domains, 1342 additions / 2772 deletions, 48 files)

## Hypothesis

Having reviewers emit findings as natural prose and then converting the prose to NDJSON via a cheap Haiku pass would reduce per-run cost of the `/critique` pipeline, on the theory that schema-compliance reasoning inflates Sonnet output/reasoning tokens and Haiku is ~3x cheaper per token for structured extraction.

## Method

Phase 1 of the spike plan (N=3 reviewers, one PR, cost and quality comparison). Six sibling Agent runs plus three Haiku extractions, all on PR #49, measured via `/cost` snapshot deltas in a Claude Code session.

**Controlled variables:**
- Byte-identical shared prefix (`/tmp/critique-49/shared-prefix.txt`) across all 6 reviewer runs — same PR metadata, same diff, same cache-friendly structure.
- Same reviewer role instructions across NDJSON and prose modes; only the output-mode section differed.
- `general-purpose` subagent for all Sonnet runs, `general-purpose` + `model: haiku` for extractions.

**Reviewers chosen:** critic, security-reviewer, maintainability-reviewer — mix of broad (critic), narrow (security), and style-focused (maintainability) roles.

**Kill gates (defined in advance):**
1. Cost gate: if prose-mode reviewer cost ≥ NDJSON-mode reviewer cost, kill immediately.
2. Quality gate: if recall against NDJSON baseline < 90% or field accuracy < 85%, kill after extraction.

## Results

### Cost (via `/cost` snapshot deltas)

| Reviewer | NDJSON $ | Prose $ | Δ | NDJSON findings | Prose findings |
|---|---|---|---|---|---|
| critic | $2.62 | $2.03 | −$0.59 (−23%) | 20 | 12 |
| security-reviewer | $0.96 | $1.17 | **+$0.21 (+22%)** | 4 | 2 |
| maintainability-reviewer | $1.99 | $1.97 | −$0.02 (−1%) | 19 | 19 |
| **Reviewer-side total** | **$5.57** | **$5.17** | **−$0.40 (−7%)** | **43** | **33** |

Haiku extraction step (3 calls, parallel, `model: haiku`):
- Haiku model direct cost: $0.08
- Opus orchestration overhead on the main thread (Agent-tool roundtrip for 3 spawns): $0.33
- **Total Haiku step cost: $0.41**

Net comparison:

| Mode | Cost |
|---|---|
| NDJSON (direct) | **$5.57** |
| Prose + Haiku | **$5.58** |

Essentially a wash — prose+Haiku is $0.01 *more expensive*.

### Quality

Strict `(path, line)` matching via `bs2-compare.go` showed near-zero recall — misleading on its own, so findings were inspected side-by-side.

**True semantic overlap exists** but findings land on different line anchors. Examples from the critic run:
- `handlePublish` silent project-scope strip — NDJSON says `handlers.go:1616`, prose says `handlers.go:605` (same bug, different anchor).
- `strings.Index` misuse in `extractClassName` — NDJSON says `classify_entities.go:1012`, prose says `:2500` (line 2500 does not exist in that file).
- `relatedClasses` O(n²) render — NDJSON `Editor.tsx:154`, prose `Editor.tsx:152` (near-adjacent, same issue).

**Three problems visible on inspection:**

1. **Line-anchor unreliability.** Roughly 20-30% of prose-extracted findings anchor at implausibly large line numbers (`classify_entities.go:2500`, `config.go:2257`, `types.ts:1012`) that don't exist in the referenced files. Two plausible causes, both bad:
   - Reviewer hallucinated line numbers when freed from schema discipline.
   - Haiku extractor picked up numeric tokens from elsewhere in the paragraph (confidence value, severity code, a different line reference).
   Either way, inline-comment placement regresses — `validate` would auto-degrade these to summary-only notes, losing inline-comment value.

2. **Findings-count drop.** Prose produced 23% fewer total findings (43 → 33). Not uniform — maintainability was flat, critic dropped 40%, security dropped 50%. Signal that prose reviewers are less exhaustive on PR #49 specifically.

3. **Findings are different, not strictly better or worse.** Prose mode caught real issues NDJSON mode missed (index-out-of-bounds at `mcp.go:1799`, silent no-op on remove at `mcp.go:1143`, dead `orphanIdx` at `mcp.go:1737`). NDJSON caught real issues prose missed (`applied` counter inflation in `handleExtractConcepts`, `curator.go:313` DomainFeedback reference). Semantic recall estimated at ~30-40% by inspection, not measurable by the strict matcher.

### Kill gates evaluated

| Gate | Threshold | Actual | Pass? |
|---|---|---|---|
| Cost | prose+Haiku < NDJSON | $5.58 vs $5.57 | **Fail (wash)** |
| Recall | ≥ 90% vs NDJSON | ~30-40% semantic | **Fail** |
| Line-anchor accuracy | not pre-specified; emerged as blocking | ~70-80% | **Fail** |

## Verdict

Kill. Three independent reasons:

1. No material cost savings once Haiku orchestration overhead is counted.
2. Line-anchor reliability regresses — directly breaks the inline-PR-comment workflow.
3. Findings drift between modes (disjoint sets) means we'd need to ensemble both to preserve recall, which blows up cost further.

## What this doesn't rule out

- **Other spike designs**: pre-computed per-file summaries (`sauce-r5e`) address a different part of the pipeline (reviewer input-token reduction) and aren't invalidated by this result — though they carry their own nuance-flattening risk.
- **Different reviewer model tiers**: if future models have cheaper structured-output behavior, this could flip. The spike methodology (cheap-kill, $15 total spend) is reusable for that re-test.
- **NDJSON-tooling approach** (structured `submit_finding` tool): we already analyzed this separately and concluded it's a validity/quality play, not a cost play. Not touched by this spike.

## Reusable methodology

Cheap-kill spike cost **~$11 in this session** (H − A = $15.31 − $4.16 = $11.15, well under the $15 phase-1 budget). Pattern for future model-substitution spikes:

1. Build byte-identical shared prefix file once (controls cache behavior).
2. Run N identical reviewers in two modes back-to-back (same PR, same session).
3. Bracket each Agent spawn with `/cost` snapshots.
4. Write a simple compare script that expects the baseline NDJSON anyway — even a low-recall number is diagnostic if you eyeball the findings afterward.
5. **Always inspect the actual findings.** The compare script's strict matcher gave recall = 0%; side-by-side inspection gave recall ≈ 30-40%. The matcher wasn't wrong, but it couldn't tell the full story alone.

## Artifacts

- `.claude/skills/critique/templates/reviewer-prompt-suffix-prose.md` — prose-mode suffix
- `.claude/skills/critique/templates/haiku-extraction-prompt.md` — extraction prompt
- `/tmp/critique-49/*-prose.txt`, `*-extracted.ndjson` — raw phase-1 outputs (ephemeral, `/tmp`)
