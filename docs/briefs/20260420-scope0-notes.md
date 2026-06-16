# Context Engine — scope 1 proposal

## where we are

The full Context Engine vision is ambitious: agents retrieve relevant business context for any task, powered by automated ontology building, hypermedia-based indexing, and graph-backed retrieval. We've been exploring three hard problems in parallel:

1. **Hypermedia indexing** — organizing context around concepts with canonical URLs so agents can discover and traverse knowledge efficiently.
2. **Automated ontology building** — generating structured ontologies from unstructured data and knowledge products.
3. **Graph-backed ground truth** — proving that conclusions can be traced through an ontology-based graph (what our Datalog demos show).

After our conversation on Friday and thinking more about it, I feel we are missing some pieces in how we scope this.

## the question we should be asking

The question is _not_ whether the graph and ontology work matters — it does, and we'll keep building it. The question is: **what can we ship to customers now, and iterate on alongside the more complex pieces of the product/vision?**

Ontologies are notoriously hard to get right.
The automated ontology building and the graph proof system will take time to mature. Meanwhile, there's a piece of the vision that's immediately shippable and, I'd argue, is the thing that will actually drive real-world agent performance — not on benchmarks, but in production.

## the feedback loop is the product

The feature that compounds over time is the **human feedback loop**: the ability for subject matter experts to add, correct, and maintain a knowledge base and a list of facts that agents consume — scoped down to something we can ship fast.

Today, the closest thing people have is `.md`-based memory files. (The "Karpathy's style"). These fail in practice at scale because they're hard for non-engineers to operate (even with Claude's help) and they don't support collaboration. We can do better with a knowledge base and lightweight fact management layer that lets teams collaboratively maintain business context — add facts, correct mistakes, expire stale information — and have that context flow to agents immediately.

(Skills are still an open question)

## proposed scoping

**Scope 1 (ship by end of month):** Knowledge base and fact loop with basic browser-based file and project management. A collaborative context store that agents can query, humans can edit, and that improves over time through usage. This is quickly achievable and shippable to early customers.

For data analytics, it means that a Data Analyst can upload new joins, new tweaks into files so it's properly consumed. The initial UX would be an API+MCP tool to retrieve content using a BM25 search in .md files + an MCP tool to suggest new facts so agents can call it.

Then there are parallel tracks that will gain momentum based on customer feedback

**The graph infrastructure** hypermedia indexing, Datalog proofs, SPARQL queries. We should continue to push the boundaries and ship as evolutions of the product rather than a prerequisite. The ontology piece in particular will keep proving hard to get perfectly right, and we shouldn't block customer value on it.

**The feedback loop** — closing the gap between what agents know and what the business knows.

The feedback loop is the mechanism that keeps context aligned with business reality over time. Today we have the building blocks (curator, fact extraction, BM25 search) but they're disconnected. The work here is to wire them into a continuous cycle:

- **Incorporate facts into knowledge files.** When a subject-matter expert adds or corrects a fact through the UI, the system should propose an update to the relevant `.md` file (or create a new one) so the knowledge base stays in sync. This is the write-back path — facts flow in from humans, get structured by the curator, and land as durable context that agents consume. The PR-like review workflow we already have (impact score → approve/reject/edit) applies here.
- **Synchronize with external tools.** Facts don't only live in our system. Teams maintain context in Slack channels, Notion pages, dbt docs, Looker descriptions, and data catalogs. We need lightweight connectors that pull updates from these sources and surface them as fact proposals — not a full ETL pipeline, but enough to detect when upstream definitions change and flag them for review.
- **Handle temporal facts.** Some facts have expiration dates ("exclude Q3 2024 data due to migration — valid until backfill is complete"). The system needs to track `fact_expiry` and `validity` properties, automatically flag expired facts for review, and ensure agents don't serve stale context. The maintenance agent should surface facts approaching expiry before they silently go stale.
- **Detect discrepancies and duplicates.** When a new fact conflicts with an existing one, the system should flag both and propose a resolution rather than silently overwriting. Agents should also surface contradictions they encounter during execution — e.g., "queries involving table Y consistently fail" can trigger a fact proposal. Cross-referencing against the graph catches semantic duplicates that keyword matching misses.
- **Learn from agent traces.** Every agent execution produces a trace: what context was retrieved, what tools were called, what decisions were made, what the outcome was. Parsing these traces at scale lets us identify patterns — which facts are most retrieved, which are never used, where agents fail repeatedly. This is the automated half of the feedback loop: traces surface gaps in the knowledge base that humans can then fill.

**The Ontology builder** — automating the structure that makes facts queryable.

The ontology builder turns unstructured knowledge into a typed, navigable graph. We have a working pipeline (grouper → proposer → builder) but it currently operates on column definitions and needs to generalize. The remaining work:

- **Generalize beyond column definitions.** The current grouper (`grouper.go`) auto-creates domains and groups from `ColumnDef` inputs. We need equivalent entry points for other source types — document corpora, API specs, dbt manifests — so the ontology reflects the full breadth of a customer's data landscape, not just their schema.
- **Improve LLM-assisted relationship proposals.** The proposer uses embedding similarity as a pre-filter, then LLM for high-confidence relationship proposals. This works but needs tuning: too aggressive and you get noise; too conservative and you miss connections. We need a calibration loop where human accept/reject decisions on proposed edges feed back into the proposer's prompts and thresholds.
- **Domain auto-discovery.** Today domains are either explicitly assigned or inferred from column prefixes. For a real customer ontology, domains should emerge from the data — clustering related concepts and letting the LLM propose domain boundaries. The ontologist tool already attempts this; the work is making it reliable enough for production.
- **Incremental rebuilds.** The current `Build()` method processes everything from scratch. As the graph grows, we need incremental builds: detect what changed in the source material, propose only the delta, and merge cleanly with existing structure. The operation-based mutation model (`models.Operation` arrays) gives us the right primitive — we need the diffing logic on top.
- **Dry-run and preview.** The `DryRun` flag exists in `BuildRequest` but the UX isn't there yet. Before applying an ontology build, users should be able to preview proposed nodes, edges, and domain assignments — and selectively accept or reject parts of the proposal. This is especially important for the first build on a new customer's data.

## why this ordering

- I'm convinced the fact loop delivers immediate, tangible value to customers today — in particular for analytics agent use cases.
- It gives us real usage data and feedback to inform how the ontology and graph layers should actually work.
- Ontology building gets better when you already have a corpus of curated facts to learn from.
- We hit our end-of-April prototype milestone with something customers can actually use, not just a demo.

## open questions

- should we also add a skills marketplace to the first scope. It's at the limit of context and ai gov but having them also a comprehensive context picture to better answer problems.
