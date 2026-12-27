# ADR-0007 — Receipt publication authority, short commit lock, supersession and post-commit maintenance

- **Status:** Accepted — architectural direction; commit sequence details proposed
- **Decision date:** Not recorded separately; direction recorded in the 2026-12-27 revision 3 specification
- **Recorded:** 2026-12-27
- **Owner / approval basis:** Engineering Director directions in `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §0.1 items 4–6, §4.1–§4.5
- **Normative specification:** [`../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md) §3.1, §4.1–§4.5; proposed schema [`MAD_RECEIPT_V3_SCHEMA.json`](../design/MAD_RECEIPT_V3_SCHEMA.json)
- **Related records:** `DESIGN-014`, `DEBT-016`, `BUG-079`, `BUG-080`, `BUG-081`, `UI-104`, PR #142, PR #143

## Problem and context

Publication must remain coherent through concurrent refresh, interruption and
failure while multi-GB row databases are finalized and hashed. The current
transaction (`MADPublicationCommitPendingResultWithHooks` at `bef96a590`) stages
maps/rows, writes telemetry, then under the publication lock hashes
`definitionSha256`, replaces the stable map, copies/fsyncs retained maps and rows,
writes and fsyncs `generation.json`, writes the committed marker, and restores
snapshots on failure. Measurements indicate ~3.7 s/GiB for portable Windows
digests and the default lock acquisition timeout is 30 s; holding the shared
lock during result-sized hashing does not scale. Auxiliary artifacts (stable
map, format marker, telemetry, prune) are not the commit authority but current
failure handling can mix them with the commit outcome.

## Decision

### Approved architectural direction

- The authoritative receipt's successful atomic durable publication is the
  committed generation. For v3 the strictly necessary commit artifacts are
  finalized row databases, retained maps with their embedded markers, the
  lease/pin coordination needed for cleanup, and the receipt
  `generation.json` with `publication.state:"committed"` and its integrity/
  association fields.
- Expensive preparation and digesting happen **outside** the shared publication
  lock under exclusive staged-generation ownership/leases. The lock critical
  section is short and independent of result file size: revalidate
  preconditions/identities/definition/parameters/context/supersession, finalize
  constant-size metadata, and commit the receipt atomically.
- `publishedAt` is the commit-attempt timestamp finalized under the lock after
  successful precondition revalidation, immediately before the atomic rename of
  the prepared receipt; it is not data execution time and does not claim when a
  later durability completion occurred. `metadataSha256` is finalized with it.
- After a confirmed commit, auxiliary/maintenance failures (stable map, format
  marker, telemetry cleanup, prune) never roll back or delete the committed
  receipt/generation. Delayed or retried maintenance must revalidate the
  current committed `publicationId` before changing auxiliary state and must
  abandon work prepared for a superseded publication.
- A writer that started from base publication P must not silently overwrite a
  newer publication Q committed meanwhile; supersession/preconditions are
  checked under the lock and a conflicting candidate is refused before commit.

### Proposed implementation details

- Commit sequence: (1) stage rows/maps/markers under a staging lease outside
  the lock, close all writer handles and fsync finalized files; (2) stream
  digests/lengths and prepare receipt content except final `publishedAt`/
  `metadataSha256` outside the lock; (3) acquire lock, revalidate lease/file
  identity/definition/parameter/context/supersession, finalize `publishedAt`
  and small metadata checksum, write/fsync small prepared receipt, rename over
  `generation.json`, fsync receipt and parent; (4) report confirmed commit;
  (5) post-commit maintenance with publication-id revalidation and
  reconciliation on retry/restart.
- Failure states distinguish before-commit failure, atomic replacement failure,
  replacement succeeded with durability confirmation failed/crash (explicit
  indeterminate/possibly-committed; never report "nothing published" and never
  auto-roll back; inspect current receipt on retry/restart), confirmed commit,
  post-commit maintenance failure (success with maintenance warning), and
  cancellation before/after rename.
- Stale auxiliary files are allowed only as documented warnings while a valid
  v3 receipt exists; a v3 map marker with missing/invalid receipt indicates
  incomplete modern publication, never legacy.

### Implemented today

- Current v1/v2 transaction and rollback behavior at `bef96a590` remain in
  force. R1.0A/B fault/rollback tests cover a subset at process-termination
  boundaries. No v3 staging lease, commit-authority split, outside-lock
  digesting, supersession check, maintenance identity revalidation or
  indeterminate-durability status is implemented. R1.0D2A (2026-12-27,
  implementation commit `20d42fafe`, in review) adds only the metadata model
  (including `publication.state == committed` validation), the pure
  `metadataSha256` helper and canonical receipt-file serialization; no writer,
  commit ordering, lock/lease or publication activation changes.

### Deferred or unresolved

- Owner approval of the v3 commit sequence/failure table and machine
  maintenance-warning contract (`DESIGN-014` items 4; `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`
  §11 row 4).
- Power-loss/filesystem durability claims remain deferred (`DEBT-016`); these
  semantics cover observed atomic-replace/fsync success and failure handling,
  not measured storage-device power-loss guarantees.

## Alternatives and rationale

- **Hash and finalize under the shared publication lock:** simpler ordering but
  ties lock hold time to result size (multi-GB digests) and risks lock timeout/
  contention; staging leases plus short-lock revalidation preserve correctness
  without result-sized I/O under the lock.
- **Use the stable compatibility map or format marker as commit authority:**
  makes post-commit cleanup failures irreversible-looking and complicates
  legacy compatibility; the receipt is the unambiguous committed record, while
  auxiliary files are reconciled from it.
- **Roll back/delete on auxiliary failure after receipt commit:** would destroy
  a confirmed committed generation because of telemetry/prune/stale-map
  maintenance errors; instead report a maintenance warning and reconcile.
- **Write `publishedAt` before the lock or at preparation time:** would not
  represent the actual commit attempt and could be stale if preconditions wait;
  finalize under the lock immediately before the commit rename.
- **Allow last-writer-wins overwrites:** a concurrent writer could silently
  supersede a newer publication; precondition/supersession checks refuse
  conflicting candidates.

## Consequences and trade-offs

- Lock duration becomes metadata/identity-bound instead of file-size-bound;
  large digest work can proceed concurrently outside the lock while staged
  generations remain isolated and unreferenced.
- Auxiliary artifacts (stable map, format marker) may be stale after a crash or
  maintenance failure; v3 readers use the receipt, legacy/v1/v2 readers may see
  prior compatibility data until reconciliation (documented pre-release limit).
- A stale in-place modification between digest and commit that preserves all
  identity metadata is outside the accidental model unless fresh hashing or OS
  controls are used; accidental metadata changes are detected by identity
  checks. Files remain mutable by same-user external processes.
- Indeterminate durability leaves both generations/evidence on disk; callers
  receive unconfirmed status and must inspect current receipt on retry/restart.

## Compatibility implications

v3 readers must not treat stale auxiliary maps/markers as authoritative while a
valid receipt exists, and a stripped modern publication (marker without receipt)
must fail closed instead of falling back to legacy. New maintenance-warning
machine detail may be additive; existing CLI exit codes remain unless the owner
approves extensions. A changed commit authority, lock discipline or receipt
state contract requires a superseding ADR.

## Normative specification

`MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §3.1 (artifact authority), §4.1
(commit artifacts), §4.2 (commit sequence), §4.3 (sufficiency/supersession/
residual limits), §4.4 (outcome states/cancellation/recovery), §4.5
(failure-state table). Proposed schema `publication.state`.

## Enforcement and regression tests

- Existing: R1.0A/B interruption/rollback tests at process-termination
  boundaries; R1.0C private identity/commit experiments are not production
  tests.
- Added in R1.0D1.5: fixtures cover publication state, temporal association,
  stale-auxiliary-map warning, map-marker publication associations and
  indeterminate-boundary disclosure expectations; no production commit code is
  exercised.
- Pending: D4 deterministic fault injection at every §4.5 stage, lock-duration/
  scaling instrumentation proving no result-sized hashing under lock,
  supersession, maintenance identity revalidation, restart reconciliation and
  cancellation-after-rename tests on macOS/Linux/Windows.

## Related issues, PRs and superseding decisions

`DESIGN-014` (receipt/commit decisions), `DEBT-016` (durability limits),
`BUG-079` (stripped modern/legacy), `BUG-081` (case-probe namespace instability
during atomic replacement). PR #142 merged R1.0C; PR #143 merged revision-3
`publishedAt`/maintenance revalidation clarifications.
