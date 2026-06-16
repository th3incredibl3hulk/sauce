// Package migrations embeds Brain's goose migration files.
//
// Migrations live in this directory as `NNNN_name.sql` and are embedded
// at build time. Goose reads them via FS.
package migrations

import "embed"

//go:embed *.sql
var FS embed.FS
