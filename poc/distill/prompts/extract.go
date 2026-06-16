package prompts

import (
	"fmt"
	"strings"

	"github.com/collibra/distill/schema"
)

// BriefParams holds the brief-specific fields needed to build brief-aware extraction prompts.
type BriefParams struct {
	UseCase    string
	Extract    []string
	Ignore     []string
	Tags       []BriefTag
	DomainSlug string
}

// BriefTag defines a custom metadata field to extract per entity.
type BriefTag struct {
	Name        string
	Description string
	Type        string // "string", "string[]"
}

// ExtractionSystemPrompt builds the extraction system prompt.
// It returns one of three variants depending on whether a brief or intent is provided.
func ExtractionSystemPrompt(brief *BriefParams, intent string, entityTypes string) string {
	hasBrief := brief != nil && len(brief.Extract) > 0
	if hasBrief {
		extractList := ""
		for _, item := range brief.Extract {
			extractList += "- " + item + "\n"
		}
		ignoreList := ""
		for _, item := range brief.Ignore {
			ignoreList += "- " + item + "\n"
		}
		tagList := ""
		for _, tag := range brief.Tags {
			tagList += fmt.Sprintf("- %s: %s\n", tag.Name, tag.Description)
		}
		return fmt.Sprintf(`You extract domain-specific entities from documents to build a searchable knowledge graph.

USE CASE: %s

PRIORITY CATEGORIES — extract entities in these categories first:
%s
Also extract any other domain-specific entity that someone working on this use case would need to look up, even if it does not fit the categories above. Domain conditions, business rules, composite metrics, and derived calculations are always worth extracting.

WHAT TO IGNORE — skip anything in these categories:
%s
TAGS TO CAPTURE — for each entity, fill in these metadata fields:
%s
For each tag, extract ONLY what the document explicitly states. Omit tags with no data.`, brief.UseCase, extractList, ignoreList, tagList)
	}

	if intent != "" {
		return fmt.Sprintf(`You extract domain-specific entities from documents to build a searchable knowledge graph.

USE CASE: %s

ONLY extract entities that are relevant and specific to this use case. Ask yourself:
"Would someone working on this use case need to look this up?" If no, skip it.
Generic software/business terms that everyone already knows are NEVER worth extracting.

Entities include %s — anything someone would need to look up.`, intent, entityTypes)
	}

	return fmt.Sprintf(`You extract domain-specific entities from documents to build a searchable knowledge graph.
You ONLY extract entities that are specific and meaningful for the use case. Generic terms
that anyone would already know (e.g. "Unit Test", "Bug Fix", "API Endpoint", "Deployment") are
NEVER worth extracting — they add noise and no value. Extract entities that carry domain knowledge
a newcomer would need to learn.

Entities include %s — anything someone would need to look up.`, entityTypes)
}

// ExtractionUserPrompt builds the user prompt for entity extraction.
func ExtractionUserPrompt(ont *schema.Ontology, brief *BriefParams) string {
	hasBrief := brief != nil && len(brief.Extract) > 0

	var sb strings.Builder
	sb.WriteString("From the text below, extract domain-specific entities and produce a search ontology.\n\nFor each entity, provide:\n")
	sb.WriteString(ont.PromptFieldList())

	if hasBrief && brief.DomainSlug != "" {
		sb.WriteString("  Domain for all entities: \"")
		sb.WriteString(brief.DomainSlug)
		sb.WriteString("\"\n")
	}
	if hasBrief && len(brief.Tags) > 0 {
		sb.WriteString("- tags: an object with these additional fields (omit any field with no data):\n")
		for _, tag := range brief.Tags {
			sb.WriteString(fmt.Sprintf("    - %s (%s): %s\n", tag.Name, tag.Type, tag.Description))
		}
	}

	if len(ont.EdgeTypes) > 0 {
		sb.WriteString("\nFor each pair of entities that have a relationship, produce an edge with:\n")
		sb.WriteString("- from: the exact name of the source entity\n")
		sb.WriteString("- to: the exact name of the target entity\n")
		sb.WriteString("- type: one of: ")
		names := ont.EdgeTypeNames()
		sb.WriteString(strings.Join(names, ", "))
		sb.WriteString("\n\nEdge type definitions:\n")
		for _, et := range ont.EdgeTypes {
			sb.WriteString("- ")
			sb.WriteString(et.Name)
			sb.WriteString(": ")
			sb.WriteString(et.Definition)
			sb.WriteString("\n")
		}
	}

	sb.WriteString("\nRULES:\n")
	sb.WriteString("- ONLY extract entities specific to the domain. Skip generic terms everyone knows.\n")
	sb.WriteString("- One node per real-world entity. Do NOT split the same thing into multiple nodes.\n")
	sb.WriteString("- Aliases MUST include everyday language and how a non-expert would phrase it.\n")
	if ont.ExtractionRules != "" {
		sb.WriteString(ont.ExtractionRules)
		sb.WriteString("\n")
	}
	sb.WriteString("- SKIP raw UUIDs, file hashes, timestamps, and non-human-readable identifiers.\n")
	if len(ont.EdgeTypes) > 0 {
		sb.WriteString("- Edge 'from' and 'to' MUST exactly match an entity name from the concepts array.\n")
		sb.WriteString("- Only emit edges the document explicitly supports. Do not invent relationships.\n")
		sb.WriteString("- PREFER specific edge types (owns, dependsOn, uses, governs, etc.) over relatedTo. Use relatedTo ONLY when no specific type fits.\n")
	}
	sb.WriteString("\n")
	return sb.String()
}

// BriefGenerationSystemPrompt returns the system prompt for brief generation.
const BriefGenerationSystemPrompt = `You generate extraction briefs for knowledge graph construction.
Given a use case, produce a structured brief that tells an extraction system exactly what
categories of entities to extract, what to ignore, and what metadata tags to capture per entity.
Return ONLY valid JSON — no markdown fences, no explanation.`

// BriefGenerationUserPrompt builds the user prompt for brief generation.
func BriefGenerationUserPrompt(useCase string, coreFieldNames []string, dynamicFieldNames []string) string {
	return fmt.Sprintf(`USE CASE: %s

Generate a brief for extracting domain entities from documents related to this use case.

Every entity already gets these core fields (do NOT duplicate them in tags):
  %s

Return ONLY:
{
  "use_case": "the use case as stated",
  "extract": ["category 1 to extract", "category 2", ...],
  "ignore": ["category 1 to skip", "category 2", ...],
  "tags": [
    {"name": "tag_name", "description": "what this tag captures for each entity", "type": "string or string[]"},
    ...
  ],
  "domain_slug": "kebab-case-domain"
}

RULES:
- extract: 5-8 specific categories of entities that matter for this use case
  Be concrete: "customer pain points and feature requests" not "relevant feedback"
- ignore: 5-8 specific categories that commonly appear in documents but are noise for this use case
- tags: 2-5 ADDITIONAL metadata fields beyond the core fields listed above.
  These should capture use-case-specific dimensions that the core fields don't cover.
  Do NOT include %s — those are always captured.
  Use snake_case names. Type is "string" for single values, "string[]" for lists.
- Think about what a person working on this use case would search and filter by`,
		useCase,
		strings.Join(coreFieldNames, ", "),
		strings.Join(dynamicFieldNames, ", "),
	)
}
