package models

import "time"

// ProjectSource tracks a discrete data source that has been ingested into a project.
type ProjectSource struct {
	ID            int64     `json:"id"`
	ProjectID     string    `json:"projectId"`
	SourceType    string    `json:"sourceType"`
	Name          string    `json:"name"`
	BasePath      string    `json:"basePath"`
	DocumentCount int       `json:"documentCount"`
	CrawledAt     time.Time `json:"crawledAt"`
	CreatedAt     time.Time `json:"createdAt"`
}
