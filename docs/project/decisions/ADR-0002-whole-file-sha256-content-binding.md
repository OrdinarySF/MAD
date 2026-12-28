# ADR-0002 — Whole-file SHA-256 binding of finalized result files and retained maps

- **Status:** Accepted — architectural direction; receipt v3 metadata validation implemented in R1.0D2A (in review); content verification and writer proposed
- **Decision date:** Not recorded separately; owner direction recorded 2026-12-21 and Engineering Director direction in the 2026-12-27 revision 3 specification
- **Recorded:** 2026-12-27
- **Owner / approval basis:** Owner-approved D3 integrity objective (`MAD_RESULT_INTEGRITY.md` §3) and owner direction on whole-file SHA-256; receipt v3 mechanism remains subject to independent review and implementation acceptance
- **Normative specification:** [`../design/MAD_RESULT_INTEGRITY.md`](../design/MAD_RESULT_INTEGRITY.md) §3 (D3); [`../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md) §3, §5.3–§5.4, §6.4, §8.1; proposed schema [`MAD_RECEIPT_V3_SCHEMA.json`](../design/MAD_RECEIPT_V3_SCHEMA.json)
- **Related records:** `BUG-073`, `BUG-079`, `BUG-080`, `BUG-083`, `BUG-084`, `DESIGN-014`, `DESIGN-015`, `DESIGN-017`, `DEBT-016`, `DEBT-017`, PR #142, PR #143

## Problem and context

R1.0 reproduced silent incorrect success after same-count row edits, row swaps,
offsetting changes, truncation and incomplete databases because the receipt
recorded only existence, non-zero size, row count and declared schema. The
owner-approved D3 objective covers **accidental** storage corruption,
incomplete operations, unintended modifications, publication/metadata
inconsistencies, generation substitution and preservation of reviewed identity.

## Decision

### Approved architectural direction

- Bind finalized result content with whole-file SHA-256 digests and exact byte
  lengths recorded in the publication receipt.
- Use a shared streaming SHA-256 component with established platform backends
  (CommonCrypto, OpenSSL EVP where already linked, Windows CNG BCrypt) and a
  portable `MADSHA256` fallback; do not add a new third-party dependency.
- Composition uses per-entry content verification plus whole-receipt
  relationship/completeness validation. A composed publication's metadata and
  node plan are validated as a unit; row content is verified per consumed entry
  (the root and every node the renderer/export actually consumes).

### Proposed implementation details

- Receipt v3 records per result entry (root inline and each node):
  `integrity = {rowFileSha256, rowFileBytes, columnMapSha256, columnMapBytes}`
  over the exact finalized `.maddb` and `.mdcache` bytes.
- Verification order: stream the digest/length over owned descriptors, then
  parse the retained map and columns only from the verified map byte buffer,
  then re-check map-marker associations (`publicationId`, `entryGeneration`,
  `queryIdentifier`, `receiptVersion`).
- `integrityAlgorithm` is `sha-256`; capability `content-integrity-sha-256` is
  required. Whole-file verification is the default; canonical logical row
  digests, segmented/lazy verification and a custom SQLite VFS are not part of
  this direction.

### Implemented today

- R1.0A (PR #140, `906a225be`) enforces row-file/count integrity and error
  propagation; R1.0B (PR #141, `bef96a590`) validates schema/map/cell structure.
- R1.0D1 (PR #143, `34c35e383`) implements the shared `MADStreamingSHA256`
  component in `MADFoundation/Source/MADStreamingSHA256.{h,m}` with Apple,
  Linux and Windows tests and benchmarks, including sticky terminal-failure
  recording when `error:NULL` is passed.
- **R1.0D2A (2026-12-27, branch `feat/r10d2a-receipt-v3-metadata`,
  implementation commit `20d42fafe`, in review):** the receipt v3 metadata
  model records and validates `integrity` digest/length fields (lowercase
  SHA-256 hex and positive JSON-safe byte lengths) and compares supplied map
  digest/length observations against them. It does not open or hash row
  databases or retained maps, parse map bytes, verify content or implement
  verified-result ownership; those remain D2B/D3/D4. No receipt v3 content
  digest is emitted or verified by production publication or consumption code;
  `BUG-073`, `BUG-079` and `BUG-080` remain open.

### Deferred or unresolved

- Verification timing/frequency and adversarial TOCTOU boundaries
  (`DESIGN-014`); canonical logical row encoding tied to `DESIGN-008`.
- Production reader/writer integration (R1.0D2–D4) and durability/power-loss
  coverage (`DEBT-016`).

## Alternatives and rationale

- **Canonical/logical row digest:** would allow semantic equivalence across
  encodings, but requires agreeing a logical encoding/equivalence contract that
  is still pending (`DESIGN-008`); whole-file digests bind the exact published
  bytes now without risking semantic approximation.
- **Segment/page-level digest:** lower first-page cost but adds segment
  boundaries, storage and verification-cache complexity before a latency budget
  is approved; designed as a future optimization only.
- **Per-read custom SQLite VFS hashing:** large platform/complexity surface and
  still cannot prevent same-user adversarial writes without keys or OS controls;
  rejected for the accidental objective.
- **Signing/authenticity:** provides coherent-rewrite resistance but requires key
  management and a threat-model change explicitly outside this direction.

## Consequences and trade-offs

- Any byte change to the row file or retained map changes its digest; same-size
  and same-count mutations are detectable.
- Hashing multi-GB results costs time and I/O; accelerated backends are ~290
  MB/s–3.1 GB/s in the recorded environment while portable `-O0` builds are much
  slower, so digesting is kept outside the publication lock (ADR-0007).
- **Limited accidental objective:** this is not proof of authenticity, does not
  resist a coherent rewrite of data and metadata, and does not detect same-inode
  modification after the last verification boundary unless identity/snapshot
  controls apply. It is not a power-loss durability guarantee.

## Compatibility implications

v1/v2 receipts keep their existing behavior and report `content: not-checked`
or `unverified historical`; they are never silently treated as content-bound.
Unknown `integrityAlgorithm` or required capability values are refused
unsupported without legacy fallback. A changed digest algorithm or digest scope
requires a new receipt version/capability and a superseding ADR.

## Normative specification

`MAD_RESULT_INTEGRITY.md` §3 (D3). `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`
§3 (verified-result content binding), §5.3–§5.4 (fields, associations, map
markers), §6.4 (composition per-entry policy), §8.1 (metadata/content cases).
Proposed schema `$defs/integrity`, `sha256`.

## Enforcement and regression tests

- Existing: R1.0A/R1.0B process and framework tests; PR #143
  `MADStreamingSHA256Tests.m` across Apple, Linux and Windows verifies streaming
  digests, failure stickiness, null-error reporting and descriptor semantics.
- Added in R1.0D1.5: `scripts/conformance/fixtures/receipt-v3/` fixes
  independently computed row-file/map digest expectations and validates content
  substitution expectations at the digest-comparison level; the Python reference
  checker uses only standard-library `hashlib` and never invokes MAD code.
- Pending: D2–D4 production content verification, same-count/row-media
  substitution refusal, retained-map substitution, post-pin mutation and
  fault-injection tests from §10.2; `DEBT-017` remains open for permanent
  production acceptance coverage.

## Related issues, PRs and superseding decisions

`BUG-073` (content binding), `BUG-079` (legacy/stripped modern), `BUG-080`
(derived layout), `BUG-083` (permissions), `BUG-084` (restamp),
`DESIGN-014`/`DESIGN-017`, `DEBT-016`/`DEBT-017`. PR #140/R1.0A, PR #141/R1.0B,
PR #142/R1.0C design, PR #143/R1.0D1 component.
