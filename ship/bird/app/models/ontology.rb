# frozen_string_literal: true

module Ontology
  PREFIX = "ce:"

  # Note types
  NOTE           = "#{PREFIX}Note"
  CONCEPT_NOTE   = "#{PREFIX}ConceptNote"
  PAGE           = "#{PREFIX}Page"
  AGENT_AUTHOR   = "#{PREFIX}AgentAuthor"
  DISTILL_AUTHOR = "#{PREFIX}DistillAuthor"

  # Overlay names
  DEFAULT_OVERLAY = "default"

  # Edge relation types
  REL_REFERENCES     = "#{PREFIX}references"
  REL_EXTRACTED_FROM = "#{PREFIX}extractedFrom"
  REL_RELATED_TO     = "#{PREFIX}relatedTo"
end
