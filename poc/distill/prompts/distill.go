package prompts

import "fmt"

// DistillSystemPrompt is the system prompt for entity curation/classification.
const DistillSystemPrompt = `You are a knowledge graph curator.
Given a use case and a batch of entities with graph context, classify each entity into a use-case-specific type.
Each entity includes its connection count (degree centrality) and top neighbors — use these structural signals alongside evidence.
High-degree entities connected to many diverse neighbors are likely important. Isolated entities with few connections and no meaningful evidence are likely noise.
Return ONLY a JSON object.`

// DistillUserPrompt builds the user prompt for entity distillation/classification.
func DistillUserPrompt(useCase string) string {
	return fmt.Sprintf(`USE CASE: %s

Below is a batch of entities from a knowledge graph. Each has:
- Name and current generic class
- Connection count (degree centrality — higher means more central to the graph)
- Top neighbors (entities directly connected via relationships)
- Sample evidence (facts extracted from source documents)

For each entity, decide:
1. What broad ontological type it belongs to — a small foundational category like Person, Organization, Event, Location, Metric, Process, Asset, Condition, Specification
2. Or mark it as "irrelevant" if it doesn't serve the use case

RULES:
- Use a SMALL set of broad types (5-8 total). Think upper ontology, not micro-categories.
- Do NOT split into domain-specific sub-types — "Metric" not "Asset Performance Metric" vs "Asset Management Metric"
- Use graph structure: high-degree entities connected to diverse neighbors are likely important
- Isolated entities with few connections and no meaningful evidence are likely noise
- Use consistent type names across the batch
- Be aggressive about marking irrelevant entities — code artifacts, generic data types, internal system classes

Return: {"decisions": [{"slug": "entity-slug", "entity_type": "TypeName or irrelevant", "reason": "brief reason"}]}

Entities:
`, useCase)
}

// SubCurateUserPrompt builds the user prompt for sub-type curation.
func SubCurateUserPrompt(useCase, parentType string) string {
	return fmt.Sprintf(`USE CASE: %s

The entity type "%s" has too many entities. Split them into more specific sub-types.

Each entity has graph context: connection count, top neighbors, and evidence. Use these signals:
- Entities with similar neighbor patterns likely belong to the same sub-type
- High-degree entities within this type may represent a distinct role or function
- Evidence content reveals the entity's actual role vs its generic classification

For each entity, decide:
1. A more specific sub-type within "%s" (e.g. if parent is "Team Member": "Direct Report", "Cross-Functional Colleague", "External Collaborator")
2. Or mark as "irrelevant" if on closer inspection it doesn't belong

RULES:
- Sub-types must be SPECIFIC and ACTIONABLE — not just the parent type repeated
- Use consistent sub-type names across the batch
- If an entity genuinely has no more specific sub-type, use the parent type name as-is

Return: {"decisions": [{"slug": "entity-slug", "entity_type": "SubTypeName or irrelevant", "reason": "brief reason"}]}

Entities:
`, useCase, parentType, parentType)
}
