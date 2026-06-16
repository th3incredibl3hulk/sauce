# ADR-004: Source-Document Retention — Bird ActiveStorage Postgres Backend

## Status
Accepted — 2026-04-27

## Context

`finch-architecture.md` §9 originally deferred source-document retention as a Week 4 decision, with the default posture of "parse and discard" — upload a document, extract notes from it, delete the bytes to save storage.

The sauce-i2y demo (2026-04-30) pulled this decision forward approximately 3 weeks. The demo included multi-note Claude extraction, which creates strong operational pressure to re-process source documents: prompt improvements, new extractor versions, and bug fixes all motivate re-extraction against the original file without requiring users to re-upload. Discarding source bytes makes re-extraction impossible.

The demo's audience expectations included provenance: users want to see the original uploaded file behind any extracted notes. This is a product requirement, not just an implementation convenience.

The team chose the **retain-with-Bird-ActiveStorage-Postgres** posture: uploaded bytes are persisted in Bird via ActiveStorage with a Postgres backend (the `active_storage-postgresql` gem). All three local-dev environments (development, test, production) use the postgresql storage service. Blobs are stored as Postgres Large Objects (lo) alongside ActiveStorage's metadata tables — single-database story, no external blob store required.

This decision was made to support the demo and is documented here to close the Week 4 uncertainty.

## Decision

**Retain source document bytes in Bird using ActiveStorage with the `postgresql` backend.**

All environments use the `postgresql` storage service:
- Blobs are stored in Postgres as Large Objects (`lo_*` system functions).
- Metadata (blob keys, digests, filenames) lives in `active_storage_blobs` and `active_storage_attachments` tables.
- Single-database architecture: no external object store (S3, GCS) required.

**SourceDocument model contract:**
- `has_one_attached :file` — the uploaded file blob.
- `SourceDocumentExtractionJob` can re-enqueue against existing `SourceDocument` rows to re-extract from stored bytes.
- Soft-delete (hand-rolled via `soft_delete!` method with `update_columns` and cascading `update_all`) must coordinate with blob cleanup: `lo_unlink` is transactional and runs inside the same DB transaction as the metadata tombstone, avoiding orphaned blobs.

**Configuration:**
- `config/storage.yml` declares `postgresql` service pointing at the active Rails database.
- `config.active_storage.service = :postgresql` is set in `config/environments/{development,test,production}.rb` — all three environments use the postgresql service.
- Migrations follow ActiveStorage conventions: the standard `rails active_storage:install` migration creates `active_storage_blobs`, `active_storage_attachments`, and `active_storage_postgresql_files` (large object metadata).

## Consequences

**Enables:**
- Re-extraction without re-upload: enqueue `SourceDocumentExtractionJob` against existing `SourceDocument.document` blob to process an updated extractor or improved prompt.
- Provenance preservation: UI can link extracted notes back to the original uploaded file for audit and context.
- Single-database story: appliance deployments (Scope 0) need only Postgres; no S3 configuration, no IAM roles, no external dependencies.

**Requires careful handling:**
- **Soft-delete blob cleanup:** When a `SourceDocument` is soft-deleted, the blob must be purged transactionally. The `postgresql` backend's `purge` method calls `lo_unlink`, which is synchronous and must run in the same transaction as the metadata delete. Specifically: `lo_unlink` and the `active_storage_blobs` delete both occur on the same Postgres connection inside the surrounding transaction, so a rollback before commit reverts both. The contract is:
  - For `postgresql` backend: use `blob.purge` (synchronous, transactional).
  - For other backends (S3, GCS): use `blob.purge_later` (async, avoids holding DB connection during network I/O).
  - This coupling is explicit in the soft-delete handler and tested.
- **Large object maintenance:** PostgreSQL's `lo_*` system tables grow if blobs aren't cleaned up. Soft-delete must run reliably, or blobs accumulate. Manual vacuum (`VACUUM FULL`) may be needed in production if cleanup fails. Documented in operations runbook.
- **No automatic blob expiry:** Blobs are retained indefinitely once stored. Retention policies (e.g., "delete after 90 days") are not implemented in Scope 0; this is a Phase 2+ feature if needed.
- **Notes remain after source soft-delete:** Soft-deleting a `SourceDocument` does NOT cascade to Brain notes derived from it. Notes in Brain reference the source via `frontmatter.sourcedFrom = <source_document.id>`; those notes remain queryable after the source is soft-deleted. Consumers filtering notes by provenance must check liveness of the source document independently. A follow-up bead (sauce-h4z8 adjacent) tracks the Brain cascade path.

**Phase 2+ migration cost (acknowledged):**
When BYOC (Bring Your Own Cloud) lands and Bird runs in the customer's environment, retained blobs in the customer's Bird instance are vendor-owned data in customer infrastructure. Migration to a customer-managed ActiveStorage backend (customer Postgres, customer S3, etc.) becomes necessary. The path is:
1. Export blobs from vendor Bird's Postgres.
2. Migrate to customer's ActiveStorage instance (same interface, different backing store).
3. Re-point Bird's `RAILS_ACTIVE_STORAGE_SERVICE` to the customer instance.

This is a known operational cost, documented in `finch-architecture.md` §9.

## Known limitations

- **Global vs. per-blob service predicate:** The `active_storage_postgresql?` predicate in the soft-delete handler inspects the global `ActiveStorage::Blob.service` rather than the attached blob's own `service_name`. If an operator migrates the AS backend from `:postgresql` to another service (S3, GCS, etc.) while legacy blobs still exist as Postgres Large Objects, `soft_delete!` will take the `purge_later` branch and the PG large object will never be `lo_unlinked`. 
  - **Mitigation:** Before swapping the AS backend, run a one-shot purge of all live source_document blobs through their original service. This can be a rake task invoked pre-migration.
  - **Scope 0 impact:** Low — service migration is not planned until Phase 2+ when BYOC lands and customers bring their own object stores.

## Alternatives considered

**(a) No retention (parse and discard).** Original Scope 0 default. Rejected because:
- Makes re-extraction impossible without re-upload, blocking prompt/extractor iteration.
- Breaks the provenance story the demo requires.
- User expectation: audit trail and original context matter.

**(b) Brain blob store (store in customer VPC).** Store blobs in Brain's Postgres instead of Bird's. Rejected for Scope 0 because:
- Brain is the customer-VPC Go service; adding blob storage (with its operational concerns: large object maintenance, soft-delete contracts) adds ops complexity.
- Bird is the owner of the upload/retention surface in the current architecture. Blob storage is part of that surface.
- Phase 2+ architecture (§1.1 of `finch-architecture.md`) already expects customer data in Brain; BYOC migration would move blobs there eventually anyway. Storing them in Bird-for-Scope-0 followed by Brain-for-Phase-2+ adds an extra migration step.
- Decision: Bird owns this in Scope 0.

**(c) External blob store (S3).** Rejected for Scope 0 because:
- Appliance shape requires no external cloud dependencies. S3 requires AWS account, IAM roles, and network egress from the vendor environment.
- Scope 0 is a self-contained appliance; S3 is a follow-up if customer preference or regulatory constraints require it.
- Phase 2+ BYOC often means customer cloud (customer S3 bucket, customer Postgres, etc.). Starting with S3 in Scope 0 doesn't accelerate that path.

## Related work

- **sauce-ujvt** (soft-delete contract hardening): Implements the conditional purge logic (`blob.purge` for `postgresql`, `blob.purge_later` for others) required by this decision. Tested in `SourceDocumentSpec`.
- **Update `finch-architecture.md` §9**: Cross-link to this ADR and mark the Week 4 source-document-retention decision as "closed 2026-04-27."
