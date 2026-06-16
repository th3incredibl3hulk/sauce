package prompts

import "fmt"

// EdgeClassificationFixedSystemPrompt builds the system prompt for classifying edges
// using a fixed set of edge types. edgeTypeDescriptions should be a formatted list of
// "- TypeName: definition\n" entries.
func EdgeClassificationFixedSystemPrompt(edgeTypeDescriptions, useCase string) string {
	systemPrompt := fmt.Sprintf(`You classify relationships between entity pairs in a knowledge graph.
You MUST use one of these edge types (or "none"):

%s
Use "none" if the entities are superficially similar but not meaningfully related.
The direction matters: from_slug should be the dependent/derived entity, to_slug the source/base.`, edgeTypeDescriptions)

	if useCase != "" {
		systemPrompt += "\n\nUse case: " + useCase
	}
	return systemPrompt
}

// EdgeClassificationFixedUserPrompt builds the user prompt for classifying edges
// with a fixed set of edge types.
func EdgeClassificationFixedUserPrompt(pairsFormatted string) string {
	return fmt.Sprintf("Classify each pair. Return ONLY: [{\"from_slug\": \"...\", \"to_slug\": \"...\", \"edge_type\": \"...\", \"reason\": \"...\"}]\n\n%s", pairsFormatted)
}

// OntologyDesignSystemPrompt is the system prompt for discovering entity types.
const OntologyDesignSystemPrompt = `You design ontologies for knowledge graphs. Return ONLY a JSON array of types.`

// OntologyDesignUserPrompt builds the user prompt for entity type discovery.
func OntologyDesignUserPrompt(useCase, graphStructure string) string {
	useCaseBlock := ""
	if useCase != "" {
		useCaseBlock = fmt.Sprintf("USE CASE: %s\n\n", useCase)
	}

	return fmt.Sprintf(`%sDesign an ontology of 5-8 entity types for this use case.

The entity types should be the categories that matter most for the use case. Use the entities and their discovered relationships below as evidence of what exists in the domain, but let the use case drive what types you create.

RULES:
- The use case determines what types matter — not just what's in the data
- Types should be broad and foundational (1-2 word names)
- Every entity below should fit into exactly one type
- Relationship structure is a signal: entities that play similar roles belong together

Return ONLY: [{"name": "TypeName", "definition": "one sentence definition"}]

%s`, useCaseBlock, graphStructure)
}

// EntityClassificationSystemPrompt is the system prompt for classifying entities into ontology types.
const EntityClassificationSystemPrompt = "You classify entities into ontology types. You MUST use ONLY the types listed below — never invent new types. Return ONLY a JSON array."

// EntityClassificationUserPrompt builds the user prompt for classifying entities into types.
func EntityClassificationUserPrompt(typeList, entityList string) string {
	return fmt.Sprintf(`Classify each entity into EXACTLY ONE of these types (use the exact name, do not create new types):

%s
For each entity, return its slug and the type name it belongs to. Every entity_type value MUST be one of the names listed above.
Return ONLY: [{"slug": "...", "entity_type": "..."}]

Entities:
%s`, typeList, entityList)
}

// OntologyRefinementSystemPrompt is the system prompt for refining ontologies.
const OntologyRefinementSystemPrompt = `You refine knowledge graph ontologies for agent consumption. Return ONLY a JSON object.`

// OntologyRefinementUserPrompt builds the user prompt for ontology refinement.
func OntologyRefinementUserPrompt(useCase, ontologyStructure string) string {
	return fmt.Sprintf(`USE CASE: %s

HOW THE GRAPH IS CONSUMED:
An agent uses this ontology via two operations:
1. SEARCH: find entities by natural language keyword (e.g. "panel efficiency", "weather conditions")
2. TRAVERSE: walk typed edges from a found entity to discover related concepts (1-5 hops)

The ontology must be optimized so that traversal paths help the agent answer questions.
For example, if the agent finds "Annual Degradation Rate" and traverses, it should reach
related tables, conditions that affect it, and metrics computed from it — all within a few hops.

Review this ontology and refine it for traversal utility:
- Merge types that are too similar (an agent traversing through them gets no new information)
- Rename types to match what an agent would search for
- Remove edges that create noise (traversal dead-ends or circular paths that don't add information)
- Add edges that create useful traversal paths the agent needs but can't currently follow

Be conservative — only suggest changes that clearly improve traversal utility. If the ontology is already good, return empty arrays.

Return ONLY:
{"merge_types": [{"from": "TypeToRemove", "into": "TypeToKeep"}], "rename_types": [{"from": "OldName", "to": "NewName"}], "remove_edges": [{"from": "Type", "to": "Type", "edge_type": "type"}], "add_edges": [{"from": "Type", "to": "Type", "edge_type": "type"}]}

%s`, useCase, ontologyStructure)
}

// EdgeClassificationDiscoverySystemPrompt builds the system prompt for discovering
// edge types between entity pairs (unconstrained mode).
func EdgeClassificationDiscoverySystemPrompt(useCase string) string {
	systemPrompt := `You classify relationships between entity pairs in a knowledge graph.
Given pairs of entities with their definitions, determine the most specific edge type for each pair.

Return a JSON array of decisions. Each decision has: from_slug, to_slug, edge_type, reason.

For edge_type, discover the most specific relationship that applies. Examples of edge types:
dependsOn, computedFrom, partOf, constrains, measures, filteredBy, derivedFrom, influences, precedes, associatedWith, none

Use "none" if the entities are superficially similar but not meaningfully related.
Edge types should be specific and useful — prefer "computedFrom" over generic "relatedTo".
The direction matters: from_slug should be the dependent/derived entity, to_slug the source/base.`

	if useCase != "" {
		systemPrompt += "\n\nUse case: " + useCase
	}
	return systemPrompt
}

// EdgeClassificationDiscoveryUserPrompt builds the user prompt for discovering
// edge types between entity pairs (unconstrained mode).
func EdgeClassificationDiscoveryUserPrompt(pairsFormatted string) string {
	return fmt.Sprintf("Classify the relationship for each pair below.\n\nReturn ONLY: [{\"from_slug\": \"...\", \"to_slug\": \"...\", \"edge_type\": \"...\", \"reason\": \"...\"}]\n\n%s", pairsFormatted)
}
