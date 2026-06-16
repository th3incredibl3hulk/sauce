# Domain Ontologies

An ontology tells the extraction system **what to look for** in your documents and **how to connect it** in the knowledge graph. Without one, extraction is generic. With one, the system knows your domain's entity types, their relationships, and how to assemble context for downstream tasks like text-to-SQL.

## What's in a YAML ontology file

```yaml
name: my-domain          # identifier
version: "1.0.0"         # semver

entityTypes:              # the kinds of things to extract (→ owl:Class)
  - name: Metric
    definition: ...       # tells the LLM what qualifies

edgeTypes:                # how entities connect (→ owl:ObjectProperty)
  - name: usesColumn
    from: [Metric]        # which types can be the source
    to: [Column]          # which types can be the target

metadataFields:           # properties extracted per entity (→ sh:PropertyShape)
  - name: formula
    type: string
    promptHint: "..."     # instruction shown to the LLM during extraction

skills:                   # graph-aware retrieval plans (→ ce:Skill)
  - name: text-to-sql
    entryTypes: [Metric]
    traversalPaths:       # edges to walk at serve time
      - edgeType: usesColumn
        direction: outgoing
        targetTypes: [Column]
        label: columns
    assemblyRule: sql-context
```

## How to use it

**Use a built-in ontology:**
```bash
./ingest dir --project my-proj --ontology analytics ...
```

**Use your own YAML file:**
```bash
./ingest dir --project my-proj --ontology-file ./my-domain.yaml ...
```

**Export to standard OWL/SHACL Turtle** for use in Protégé, Oxigraph, or any RDF tool — the `ToTurtle()` method on the `Ontology` struct generates valid TTL from the YAML. See `analytics-agent.ttl` for an example.

## Creating your own ontology

1. **Copy `default.yaml`** as a starting point — it has the core fields every ontology needs (name, definition, aliases).

2. **Add entity types** — ask yourself: "What kinds of things would someone in this domain need to look up?" Each type needs a `name` and a `definition` that tells the LLM exactly what qualifies. Be specific — the definition is what steers extraction quality.

3. **Add edge types** — how do your entity types relate? Each edge has a `name`, `from` types, and `to` types. This constrains which connections the system creates.

4. **Add metadata fields** — what properties matter per entity? The `promptHint` is the instruction the LLM sees, so write it like you're telling a person what to extract. Mark domain-specific fields with `hintField: true` so they appear in assembled context.

5. **Add skills** (optional) — if you have a downstream task (like text-to-SQL), define a skill with traversal paths that walk the edges you defined. At serve time, the graph API executes these walks and assembles a context block.

## Standard alignment

The YAML maps to open standards for interoperability:

| YAML concept | Standard | Purpose |
|-------------|----------|---------|
| `entityTypes` | `owl:Class` | What kinds of things exist |
| `edgeTypes` | `owl:ObjectProperty` | How things relate (with domain/range) |
| `metadataFields` | `sh:PropertyShape` | What properties each entity has |
| `skills` | `ce:Skill` (custom vocab) | How to traverse the graph for a task |
| `@context` | Namespace prefixes | Maps short names to full IRIs |

The `@context` block at the top of each YAML declares namespace prefixes used in the Turtle export. You don't need it for extraction — it's only used when exporting to TTL.

## Quick reference

| File | What it is |
|------|-----------|
| `analytics-agent.yaml` | Full ontology for SQL analytics (9 entity types, 10 edge types, text-to-sql skill) |
| `default.yaml` | Minimal — core fields only, no entity types or edges |
| `analytics-agent.ttl` | Turtle export of analytics-agent (generated, not hand-edited) |
