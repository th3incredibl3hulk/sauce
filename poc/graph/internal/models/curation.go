package models

import "time"

// CurationEntry is a proposed graph mutation awaiting review.
// A single entry may hold one Operation (legacy) or a batch of Operations.
// When Operations is non-empty it takes precedence over the singular Operation.
type CurationEntry struct {
	ID         int         `json:"id"`
	ProjectID  string      `json:"projectId,omitempty"`
	Op         string      `json:"op"`
	Operation  Operation   `json:"operation"`
	Operations []Operation `json:"operations,omitempty"`
	Status     string      `json:"status"`
	ProposedBy string      `json:"proposedBy"`
	ProposedAt time.Time   `json:"proposedAt"`
	ReviewedBy string      `json:"reviewedBy,omitempty"`
	ReviewedAt *time.Time  `json:"reviewedAt,omitempty"`
	ReviewNote string      `json:"reviewNote,omitempty"`
	Source     string      `json:"source"`
}

// EffectiveOps returns the operations this entry represents.
// Batched entries return Operations; legacy single-op entries wrap Operation.
func (e *CurationEntry) EffectiveOps() []Operation {
	if len(e.Operations) > 0 {
		return e.Operations
	}
	if e.Operation.Op != "" {
		return []Operation{e.Operation}
	}
	return nil
}

// CurationReviewRequest is the body for approving or rejecting a curation entry.
type CurationReviewRequest struct {
	Action     string `json:"action"`
	ReviewedBy string `json:"reviewedBy"`
	Note       string `json:"note,omitempty"`
}
