# Fight: Finch business layer vs engine layer — separate deployable artifacts?

- **Slug**: 2026-04-23-finch-business-engine-split
- **Opened**: 2026-04-23
- **Invoked by**: user
- **Target claim**: There is sufficient justification to architecturally separate the business layer from the engine layer as distinct deployable artifacts in the Finch architecture.
- **Source**: conversation + docs/20260422-finch-brief.md (§9 non-goals, §10 open questions, PR #54 review thread)
- **Stakes**: reversibility=two-way-now-but-hardening-fast, blast=team, timing=this-week (Scope 0 build starts), consequence=weeks-to-quarters
- **Intensity**: standard
- **Status**: open

## Load-bearing claim
Finch's engine layer (Go backend: notes, graph, retrieval, MCP) should ship as a distinct deployable artifact from the business layer (Rails: billing, org, admin, customer-facing UX). Not just a module boundary — a separate deploy, separate repo-or-at-least-separate-artifact, with an HTTP contract between them.

## Attack vectors used
- definition hygiene, base rates, reversibility trap, second-order, stakeholder/Conway (R1)
- goalpost flag, assumptions-treated-as-facts, definition hygiene (R2)

## Rounds
### Round 1 — Opening volley
Five challenges across definition/base-rates/reversibility/second-order/Conway. User picked #1 to respond to and in doing so clarified — and narrowed — the claim substantially.

**User response**: Not a deployment split. One repo, one deploy, one on-call, possibly one container with two processes over loopback. Rails as single user-facing facade (human + agentic), Go as non-exposed engine. Justification: (a) different ecosystem advantages, (b) independent evolution / engine rewrite optionality (e.g. to Rust/Datalog), (c) SSO/Stripe integrations shouldn't be coupled to engine implementation.

### Round 2 — Flagged goalpost + language-is-upstream strike
**Fight-Me**: Goalpost logged — original claim was "separate deployable artifact" (stronger), clarified claim is "process split in one deploy" (weaker). Matches memory pattern. Pressing the real load-bearing question: the process split is a *consequence* of choosing Rails+Go (Ruby can't host Go). So defend the language split, not the deployment split. What does Rails *specifically* buy you in the next 90 days that single-language (all-Go or all-Ruby) doesn't?

### Round 3 — Terminology concession + tax-ledger strike
**User (R2 response)**: Correctly called out that I conflated "separately deployable" with "must be deployed separately." Substantive defense of Rails: ecosystem (SSO/Stripe/enterprise scaffolding), opinionated framework (decision compression), community speed-to-value. Engine volume (hundreds-of-thousands to millions of docs) rules out Rails-for-engine. Go lacks Rails-equivalent for enterprise features. Claims "microservices without the taxes" and "enforced logical separation for operational parallelism."

**Fight-Me**: Conceded the terminology point — my error, not his goalpost shift. Conceded Rails ecosystem argument on its merits. Struck on "microservices without the taxes" — named four taxes imposed by the process boundary itself (interface contract, cross-boundary transactional consistency, error translation, local dev friction) and pressed specifically on #2: Week 2 multi-user means Rails and Go both write related state, and a process boundary kills in-transaction consistency.

### Round 4 — Tax ledger resolved, pressed on timing + multi-store bet
**User (R3)**: Scoped claim to "some taxes, not all." Reframed contract-as-forcing-function (Conway/org-chart). Defended titanium-eggshell authn, simultaneous deploy killing versioning overhead, loopback-over-network simplicity, error translation as abstraction not tax. Corrected 2→3 process claim. Conceded transactional consistency is a real risk but deliberately paid early because future multi-store engine (graph/columnar/file) retrofitting is worse.

**Fight-Me**: Conceded the tax ledger strikes cleanly (Conway reframe, titanium eggshell, versioning, error translation as forcing function, 3-vs-2 processes). Remaining live attack: reversibility + timing. Scope 0 has no Rails-specific deliverables; benefits land Week 2+ and peak Week 3+ (Collibra, SSO, Stripe). Alternative path (Go monolith in Scope 0, introduce Rails at Week 2) defers the bootstrapping tax to when it earns its keep. Demanded either (a) earliest concrete Rails deliverable, or (b) falsifier for the multi-store engine bet.

### Round 5 — Concrete falsifier given; agent concedes
**User (R4)**: Promoted Rails UI MVP to first deliverable (closes the Scope 0 no-Rails-benefit window). Accepted concrete falsifier: end of month 3, if no significant engine logical extension or persistence swap (modulo unforeseen developments), the early tax was incorrect.

**Fight-Me**: Conceded. Architecture as defended is internally consistent and has a live falsifier. Closing notes: (1) durably record the month-3 review checkpoint, (2) keep the Go↔Ruby contract explicit and typed from the first Rails-facing endpoint or the Conway/forcing-function defense erodes.

## Goalposts
- [~] R1→R2 terminology flag: withdrawn on R3 after user's definitional correction
- [x] R4→R5 Rails-specific Scope 0 deliverable: resolved — Rails UI MVP promoted to first deliverable
- [ ] R5 **Month-3 falsifier**: if by end of month 3, no significant engine logical extension or persistence swap has landed (modulo unforeseen developments), the early process-boundary tax was incorrect. *Durable checkpoint recommended.*

## Exit
- **State**: conceded-by-agent
- **Fight-Me's self-assessment**: Attacked from six vectors. User conceded two early (didn't push back where I was right), ceded terminology win to me, and defended the remaining four either with Conway/forcing-function reframes that landed on the merits, scoped-claim corrections, or by producing a concrete time-bound falsifier when pressed. The fight was productive: the initial claim ("separate deployable artifact") was sharpened into a defensible narrower claim (process boundary, one deploy, with a 3-month engine-extension falsifier), and Rails UI was promoted to Scope 0 to close a real timing hole. Base-rate attack on Rails+Go-small-team-split went unplayed because I had no concrete named failure pattern — noting rather than fabricating.
- **Open threads**: Base-rate / track record (unplayed, need a real reference before firing). Durability of the month-3 checkpoint (recommended, not committed).

## Memory-informed attacks
- Watching for "defends-adjacent-principle-not-original-claim" (separation-of-concerns is not the same claim as separate-deployable-artifact)
- Watching for "strong-meta-arguments-as-escape" (Conway/Turing-flavored meta moves that rotate off the deployment question)

## Exit
- (pending)
