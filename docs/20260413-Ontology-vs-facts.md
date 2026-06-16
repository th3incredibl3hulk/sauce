# Concepts vs. facts

I feel I've failed at explaining what I meant by concepts vs. facts. Here is a document to try to explain a bit more using research/papers.

## Definitions

The most foundational framework comes from **Description Logics**, which splits a knowledge base into two layers:

- **TBox (Terminological Box)** — the schema: classes/concepts, their hierarchy, and relationships between them. This is the ontology proper. The TBox represents the structural and intensional component of conceptual relationships — this is what is generally meant by the term "ontology."

- **ABox (Assertion Box)** — the facts: specific instances, their attributes, and concrete relationships. ABox statements are the "assertion component" — facts associated with the TBox's conceptual model. Together ABox and TBox statements make up a knowledge base.

A clean way to think about it: a knowledge graph represents concrete facts about specific entities and their relationships, while an ontology represents knowledge about the structure and meaning of those facts.

**Concepts** (TBox) are reusable, abstract categories and their structural relationships — they define _what kinds of things exist_ and _how they relate_. **Facts** (ABox) are concrete assertions about specific instances — they say _what is true_ about particular things.

When extracting from text, a sentence like "Paris is the capital of France" yields both: the concepts `City` and `Country` with a `capitalOf` relation (TBox), and the specific assertion that `Paris capitalOf France` (ABox).

### Ontology creation

Gruber's classic definition (1993) is still the standard reference: an ontology is a description of the concepts and relationships that can formally exist for an agent or a community of agents.

In practice, the ontology learning literature breaks this down into a pipeline with distinct steps:

1. **Domain terminology extraction** — finding domain-specific terms via TF/IDF or similar
2. **Concept discovery** — grouping terms into concepts
3. **Synonym resolution** — merging terms that share the same meaning
4. **Taxonomic structuring** — building is-a hierarchies
5. **Non-taxonomic relation extraction** — e.g., works-for, located-in
6. **Axiom discovery** — formal rules constraining concepts

The key insight is that a concept is not just a term — it's an abstraction over multiple terms/instances. A concept like "Wine" represents all wines; a specific Bordeaux in your glass is an _instance_ (a fact). The decision of whether something is a class or a slot value depends on how important the distinction is to your domain.

### How recent LLM-based work handles this

Ontologies contain four key components:

1. **Concepts** — abstract or concrete entities derived from specific instances
2. **Attributes** — characteristics of concepts
3. **Taxonomy** — hierarchical relations between concepts
4. **Non-taxonomic relations** — specific non-hierarchical semantic relationships

The **LLMs4OL challenge** (2024–2025) formalized this into benchmarked tasks: term typing, taxonomy discovery, and non-taxonomic relation extraction, plus a newer task for extracting terms and types from raw text.

For knowledge graph construction from text, the standard approach extracts **triples** (subject–relation–object). Entities represent nodes in the knowledge graph, while relations represent links. Subjects and objects could be named entities or concepts describing a group of people, events, or abstract objects. The critical second step is then verifying these against an ontology to ensure logical consistency.

### Key papers and resources

1. **Nédellec & Nazarenko** — "Ontologies and Information Extraction"
   - <https://arxiv.org/pdf/cs/0609137>
   - Foundational paper on the interplay between ontology structure and IE.

2. **Wimalasuriya & Cimiano** — "Ontology-Based Information Extraction"
   - <https://www.cs.uoregon.edu/Reports/AREA-200903-Wimalasuriya.pdf>
   - Comprehensive survey of OBIE, covers how ontological concepts guide extraction.

3. **Noy & McGuinness** — "Ontology Development 101"
   - <https://protege.stanford.edu/publications/ontology_development/ontology101.pdf>
   - The classic practical guide on when something should be a class vs. a property vs. an instance.

4. **LLMs4OL Challenge** (2024/2025)
   - <https://www.researchgate.net/publication/384591658_LLMs4OL_2024_Overview_The_1st_Large_Language_Models_for_Ontology_Learning_Challenge>
   - Benchmarks LLMs on concept extraction, term typing, and relation discovery.

5. **"LLM-empowered Knowledge Graph Construction: A Survey"**
   - <https://arxiv.org/html/2510.20345v1>
   - Covers the EDC (Extract–Define–Canonicalize) framework and how modern systems go from raw text to concepts to schema.

6. **"Ontology Learning with LLMs: A Benchmark Study on Axiom Identification"**
   - <https://arxiv.org/html/2512.05594v1>
   - Tackles the hardest part of the pipeline: extracting formal axioms (rules/constraints on concepts).

7. **Bergman** — "The Fundamental Importance of Keeping an ABox and TBox Split"
   - <https://www.mkbergman.com/489/ontology-best-practices-for-data-driven-applications-part-2/>
   - Practical best-practices post on why the concept/fact distinction matters architecturally.

8. **PuppyGraph** — "Knowledge Graph vs Ontology: Know Differences"
   - <https://www.puppygraph.com/blog/knowledge-graph-vs-ontology>
   - Accessible overview of how KGs (facts) and ontologies (concepts) complement each other.

9. **Ontotext** — "What Are Ontologies?"
   - <https://www.ontotext.com/knowledgehub/fundamentals/what-are-ontologies/>
   - Reference on formal ontology components: individuals, classes, attributes, relations, and axioms.

## Conviction

Ontology was initially critical for "research-oriented" fields. Mostly to facilitate collaboration between teams. It was then brought into additional fields like Finance and/or Health again for collaboration and then for governance. Many large company found "Business Glossaries" as mandatory to also federated alignment in their companies while working around data.

**Such ontology efforts now become mandatory so agents can collaborate efficitently.**

What I want to test is that the "next action" approach would be as good as the graph it is sitting on top of.

I am also convinced (glossaries, asset model and data sets) would allow us to build a comprehensive business-oriented ontology models per industry.

## Vs. current product

My understanding is that we currently mix "Concepts" from actual "Facts".

The value will be in successfully playing the various things together:

1. Importing or extracting an ontology by an agent
2. Extracting facts (from the same documents as the previous ontology) by an agent
3. Organizing facts to be readable and editable by a Human
4. Allowing the most efficient fact-retrieval by always suggesting the next interesting facts for agents
5. Easing maintenance of facts at scale (with knowledge decay, duplication, contradiction)
6. Keeping an up-to-date "source of knowledge"

At launch 1. (only the importing piece if we want), 2. 3. and 4. glued together is the product.

I would plan to research around 1. or 2. in parallel of the current efforts.
