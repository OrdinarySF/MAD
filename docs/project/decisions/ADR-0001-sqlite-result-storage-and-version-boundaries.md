# ADR-0001 — SQLite result storage with independent physical-storage and logical-field version boundaries

- **Status:** Accepted — architectural direction; receipt v3 metadata reader/validator implemented in R1.0D2A (in review); writer and field-type contract proposed/deferred
- **Decision date:** Not recorded separately; direction recorded in revision 3 of the specification on 2026-12-27
- **Recorded:** 2026-12-27
- **Owner / approval basis:** Owner and Engineering Director directions recorded in `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §0.1; receipt v3 details remain subject to independent review and implementation acceptance
- **Normative specification:** [`../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md) §5.3, §5.5, §9.2–§9.3; proposed schema [`../design/MAD_RECEIPT_V3_SCHEMA.json`](../design/MAD_RECEIPT_V3_SCHEMA.json)
- **Related records:** `DESIGN-008`, `DESIGN-014`, `DESIGN-015`, `BUG-078`, `BUG-073`, PR #141, PR #142, PR #143

## Problem and context

MAD materializes report rows into SQLite row databases with retained column
maps and a publication receipt. R1.0 established that correctness depends on
knowing both the physical layout of that SQLite file and the logical meaning of
its columns, while field-type work (`DESIGN-008`/3E.3C) is still pending and
must not be guessed. A storage version, a logical field contract and the
receipt envelope can evolve for different reasons; tying them to one version
would either freeze the other axes or silently reinterpret existing data.

## Decision

### Approved architectural direction

- Keep SQLite as the published result storage representation; do not replace it
  with a new result format as part of the integrity work.
- Version physical row storage independently of logical field semantics and of
  the receipt envelope. Future physical storage changes use a new storage
  version/capability; logical field-contract additions use their own explicit
  capability/version, coordinated with `DESIGN-008`.
- Do not emit speculative field metadata. Receipt v3 proposes ordered
  `key`/`type`/`encoding` columns and an authoritative `scale` only where one
  exists; precision, nullability and temporal semantics remain deferred to
  `DESIGN-008`/3E.3C.

### Proposed implementation details

- Receipt v3 carries `rowStorage = {"format":"mad-sqlite-result","version":1}`
  with capability `row-storage-mad-sqlite-result-v1`.
- `columns` preserves logical column identity order, type token, encoding token
  and optional authoritative `scale` (1–38 for Decimal/Number where map and
  document agree; absent means no authoritative scale, not zero).
- Separate version boundaries: receipt envelope (`version: 3`), physical row
  storage (`rowStorage`), logical field contract, derived layout identity
  (`MAD-LAYOUT-DEPENDENCY-V2`) and future snapshot manifest. No boundary implies
  another's version or compatibility.

### Implemented today

- Published generations store rows in `<generation>.maddb` SQLite files with
  retained `<generation>.mdcache` column maps under the existing receipt
  v1/v2 scheme.
- R1.0A (PR #140, master `906a225be`) enforces physical row-file/count
  integrity and error propagation. R1.0B (PR #141, master `bef96a590`) validates
  ordinary-rowid table identity, physical column/declared-type consistency,
  logical map types/scales and cell storage classes within the current receipt
  format.
- **R1.0D2A (2026-12-27, branch `feat/r10d2a-receipt-v3-metadata`,
  implementation commit `20d42fafe`, in review):** `MAD/Source/MADReceiptV3*.{h,m}`
  implements the strict receipt v3 metadata reader and validator:
  `rowStorage` `mad-sqlite-result` version 1, sorted baseline capabilities,
  ordered column key/type/deterministic-encoding and authoritative positive
  scale 1–38 only for Decimal/Number, unknown column types refused
  unsupported, and no precision/nullability/temporal inference. Existing
  production writers still emit v1/v2, no v3 writer/publication is enabled,
  and `DESIGN-008`/3E.3C remain pending.

### Deferred or unresolved

- Logical field semantics — temporal kinds, decimal precision, authoritative
  nullability, provider attributes — remain pending in `DESIGN-008` and
  `DESIGN-014`. A formal compatibility baseline remains deferred by `DESIGN-015`.
- Receipt v3 exact fields and acceptance remain under independent review.

## Alternatives and rationale

- **Custom binary result storage:** rejected for this integrity stage; SQLite is
  already the proven storage path, queryable offline and covered by R1.0A/B
  validation. Replacing it is a separate architecture project.
- **One combined storage/field/receipt version:** simpler numerically, but it
  would force a receipt or logical-type change on every physical tweak, or
  silently reinterpret columns when only one axis changes. Separate boundaries
  keep unknown future constructs refusable without guessing.
- **Adding precision/nullability fields speculatively:** rejected because the
  current model cannot supply authoritative values; guessed metadata would
  violate the correctness rule against pretending to guarantee meaning.

## Consequences and trade-offs

- v3 deliberately cannot promise precision, nullability or temporal semantics;
  adding them later requires a new explicit capability/contract version.
- Older readers must refuse an unknown `rowStorage` version or unknown column
  type rather than guessing. This is a pre-release direction with no permanent
  compatibility baseline designated (`DESIGN-015`).
- Physical storage evolution can proceed under a `rowStorage` version change
  while historical v3 receipts remain byte-verifiable only for storage versions
  the reader supports.

## Compatibility implications

Existing v1/v2 receipts remain readable where practical with `content:
not-checked`; they are never reinterpreted as v3. A future physical or logical
version is recorded in capabilities and requires a reader that supports it;
unknown versions/capabilities fail closed without legacy fallback. No current
revision is designated as the formal compatibility baseline.

## Normative specification

`MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §5.3 (top-level fields), §5.5
(ordered columns and field-type boundary), §9.2 (separate version boundaries)
and §9.3 (field-type evolution and capabilities). Proposed schema:
`MAD_RECEIPT_V3_SCHEMA.json` `$defs/column`, `rowStorage`, `requiredCapabilities`.

## Enforcement and regression tests

- Existing: R1.0A/R1.0B CLI process tests
  (`CLI/Tests/run-result-integrity-r10a-tests.py`,
  `CLI/Tests/run-result-integrity-r10b-tests.py`) and Apple/Linux/Windows
  framework suites pins the current v1/v2 physical and logical validation.
- Added in R1.0D1.5: receipt v3 conformance fixtures and reference checker under
  `scripts/conformance/` validate the proposed schema shapes and semantic
  column/scale rules against fixed expectations. They are specification
  conformance assets, not production receipt enforcement.
- Pending: D2/D3 production v3 reader/consumption tests and 3E.3C field-contract
  approval/tests. `BUG-078` is fixed within v1/v2 limits; `BUG-073` remains open.

## Related issues, PRs and superseding decisions

Primary pending decisions: `DESIGN-008` (logical/temporal/field types),
`DESIGN-014` (receipt v3/verification) and `DESIGN-015` (compatibility baseline).
PR #141 merged R1.0B; PR #142 merged the R1.0C design proposal; PR #143 merged
the R1.0D1 streaming SHA-256 component and revision-3 clarifications.
