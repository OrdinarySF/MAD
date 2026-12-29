# Authoritative result integrity — approved directions and finding traceability

**Status:** internal design and continuity record. Records owner-approved
directions from Stage R1.0G (2026-12-21) separately from pending implementation
decisions. Does not authorize implementation, format changes, UI work or test
changes by itself.

**Source revision reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38`
(2026-12-21).

**Related records:** [`../registers/BUGS.md`](../registers/BUGS.md) (BUG-073 to
BUG-080), [`../registers/TECHNICAL_DEBT.md`](../registers/TECHNICAL_DEBT.md)
(DEBT-016, DEBT-017), [`../registers/DESIGN_ISSUES.md`](../registers/DESIGN_ISSUES.md)
(DESIGN-014 to DESIGN-016), [`../registers/UI_COVERAGE.md`](../registers/UI_COVERAGE.md)
(UI-104 and others), [`../STATUS.md`](../STATUS.md),
[`../registers/ROADMAP.md`](../registers/ROADMAP.md),
[`../ENGINEERING_PRINCIPLES.md`](../ENGINEERING_PRINCIPLES.md) ("Report
Integrity"), [`MAD_REFRESH_PUBLICATION.md`](MAD_REFRESH_PUBLICATION.md) §6.

---

## 0. Context

The R1.0 Authoritative Result Integrity Assessment (private evidence, 2026-12-21,
assessed revision `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38`) confirmed that a
publication receipt establishes generation identity, definition/parameter
binding, declared column metadata, a recorded row count and the existence and
non-zero size of the row database, but does not bind or verify the SQLite row
content. Warm-cache synthetic-fixture experiments demonstrated silent incorrect
success on macOS, Linux and Windows for same-count content changes, truncation
that SQLite reports as malformed, incomplete databases and stripped-publication
fallbacks, and showed that a reviewed pinned generation can change after
selection.

R1.0 was an experimental investigation: no production source, test, format or
register was changed by it. Stage R1.0G records the findings in the engineering
registers (see §5) and records the owner-approved directions below.

The approved directions are **principles and scope decisions**. They do not
choose receipt fields, encoding, algorithms, verification frequency, performance
budgets, UI layouts, file formats or implementation order; those remain pending
owner decisions recorded in `DESIGN_ISSUES.md` and §"Pending decisions".

---

## 1. D1 — Graceful failure on confirmed invalid data (owner-approved)

When data is *confirmed invalid* (for example, a verification failure under an
approved integrity contract, a failed SQLite read or a count/schema disagreement),
the affected operation must fail safely and the native application must remain
responsive and usable.

Requirements:

- Do not display confirmed invalid result data.
- Withdraw affected displayed results when invalidity is discovered.
- Preserve healthy unrelated documents and operations.
- Preserve the report definition and user edits.
- Explain the failure in actionable, understandable language.
- Offer appropriate actions such as refresh, return to design, select another
  result or close the affected report.
- Never automatically reconnect during an offline operation.
- Never silently substitute another generation.
- Preserve existing export destinations on failure.
- Preserve evidence and avoid destructive automatic recovery where practical.
- Rebuild disposable derived caches from healthy authoritative results when the
  contract permits.

The exact application UI (dialogs, banners, status-line wording, page
withdrawal, which actions are offered on each platform) remains a design and
implementation task. `UI_COVERAGE.md` records where native workflows for
verification state and failure handling are incomplete today (for example
UI-104, UI-103, UI-097). Implementing any part of this direction is subject to
the normal approval and sequencing rules.

**Boundary:** This direction describes required behavior once invalidity is
confirmed. It does not define how invalidity is detected; detection scope and
mechanisms are pending under D3 and DESIGN-014.

## 2. D2 — Compatibility baseline (owner-approved deferral)

The owner does not require permanent support for every intermediate
development-era cache and storage representation.

- Preserve existing behavior where practical.
- Avoid silent reinterpretation or destruction of historical data.
- Explicitly defer the formal compatibility baseline until the storage and
  field-type architecture is sufficiently stable.
- A future compatibility commitment must identify the supported:
  - container formats;
  - document store revisions;
  - publication receipt versions;
  - logical field-type contracts;
  - historical snapshot representations;
  - migration and refusal behavior.
- Do not designate MAD 1.0 or any specific current revision as the approved
  baseline.
- No new legacy readers or migration infrastructure are introduced by this
  direction.

**Current behavior remains as implemented:** existing legacy compatibility reads
(where present), strict receipt validation and "a modern cache failure never
falls back to legacy" remain in force. The confirmed ambiguity where a stripped
modern cache looks like a legacy cache is recorded as BUG-079; the surface
policy for legacy/unverified reads is part of pending decision D5 in
DESIGN-014, not decided by D2.

## 3. D3 — Integrity objective (owner-approved scope)

The initial integrity objective covers:

- accidental storage corruption;
- incomplete operations;
- unintended result modifications;
- publication and metadata inconsistencies;
- incorrect generation substitution;
- preservation of reviewed result identity.

Authentication against deliberate replacement of both data and verification
metadata is **outside** the initial guarantee.

- Ordinary content verification must not be presented as proof of authenticity.
- If the threat model later includes malicious local modification, a keyed
  mechanism (or the accepted residual risk) must be explicitly decided; see
  DESIGN-014.

The exact receipt fields, encoding choices, algorithm implementation,
verification frequency and performance budgets remain pending decisions
(DESIGN-014). Measurements from R1.0 prototypes (whole-file hashing and
canonical/segment digests at small/medium/large sizes) are retained in the
private assessment for that decision; they are not production estimates.

## 4. D4 — Historical report snapshots (owner-approved future product proposal)

A future product direction makes report data transparent and explicitly
preservable by users. It is recorded as a proposal; it does not authorize a new
file extension, persistent format, UI implementation or any change to current
default save behavior.

Distinguish these objects:

| Object | Owner and lifetime |
|---|---|
| Portable report definition (`.mad` document) | User-saved definition/layout; never contains credentials or materialized rows. |
| Engine-managed disposable cache | Derived from the definition and sources; purgeable; rebuilt or refused offline. |
| User-managed historical data snapshot | Explicitly saved data chosen by a user; independent of later source/refresh changes. |
| Historical report snapshot | A user-saved snapshot that also preserves the applicable report definitions/layout needed to view it later. |
| Fixed rendered archive (for example PDF) | A rendered artifact; not queryable and not a substitute for the definition or rows. |

Considered future workflows:

- View report data information: display refresh date, source identity, size,
  record count and verification status.
- Save an explicitly selected historical snapshot.
- Open a compatible historical snapshot.
- Save a portable report with an explicitly selected data snapshot.
- Manage historical snapshots.
- Clear eligible disposable cache data.
- Review and export historical results offline.

Design questions that must be answered before implementation:

- Definition compatibility: what happens when the snapshot's layout/definition
  no longer matches the current format or app version?
- Field-type compatibility: how are logical types, decimals, temporals, NULLs
  and binary values preserved and interpreted?
- Composition: does a snapshot capture the root result, contributing node
  results, or both, and how are their identities validated?
- Historical calculation and layout semantics: are aggregates/layouts
  recomputed from stored rows under current rules, or frozen as rendered?
- Confidentiality: included business data leaves the engine-managed cache and
  may contain confidential records; what consent, warnings and protection apply?
- Explicit inclusion consent: saving definitions and data together must be an
  explicit user action, never a silent default.
- Backward compatibility and refusal behavior for older/newer snapshots.
- Storage overhead, retention and cleanup ownership.
- Result origin and historical labeling (distinguish a snapshot from a live
  verified publication).
- Credential exclusion: snapshots never carry credentials or decryption keys
  beyond what the approved storage protection requires.

Current portable document and cache separation remains in force. The proposal is
tracked as DESIGN-016.

---

## 5. R1.0 finding traceability

This table is a traceability map, not a reclassification: every experiment's
outcome class is the one recorded in the original R1.0 assessment
(`MAD-R1.0-Result-Integrity-Assessment.md`, private evidence). Experiments that
share an underlying cause map to the same maintained record, but experiments
with different outcomes are listed separately so the record never blurs:

- **Silent incorrect success** — exit 0 and the requested output differs from
  the independent reference or is incomplete (data could be wrong).
- **Inconsistent metadata** — recorded metadata contradicts other evidence
  (receipt/map/files) while returned rows match the reference; no row-content
  error was observed for that experiment.
- **Explicit legacy / unverified path** — the documented compatibility path
  returned healthy rows but did not label the result as unverified, or a
  genuine legacy cache was accepted as documented.
- **Detected and refused / recovered** — a structured error was returned
  without substitution, or a damaged derived cache was rebuilt from pinned rows.
- **Correct control** — matched the reference and the documented contract.

C2-12 preserves the row count and changes the grand total 5284.41→5284.51; the
R1.0 summary's "total unchanged" annotation is superseded by this correct
reading (the assessment's per-case table records the total as 5284.51).

| Outcome class | R1.0 experiments | Observed behavior and finding | Primary record |
|---|---|---|---|
| Silent incorrect success — row content not bound | C2-01…C2-05, C2-08…C2-12, C2-P, C5-01, C5-02, C6-03b, D-02, D-11, D-12, L-02, W-02 | Same-count row edits, swaps, offsetting changes, row replacement, group-membership change, NULL/empty change, late-row change (C2-12: row count preserved, grand total 5284.41→5284.51), parameterized v2 gap (C2-P), root/node row mutation (C5-01/C5-02) and post-pin reviewed-generation mutation (C6-03b) are returned/exported with exit 0. D-02/D-11/D-12 are the Research D surface confirmations of C2-01/C2-12/C2-09; L-02/W-02 are Linux/Windows confirmations of the same-count change. No content binding exists. | **BUG-073** (Confirmed); DESIGN-014; R1.0C/D/E |
| Silent incorrect success — row count not enforced | C2-06, C2-07, C3-07, D-03, D-04 | Deleted row (C2-06/D-03), inserted row (C2-07/D-04) and valid-but-incomplete database with the same schema (C3-07) are accepted with exit 0 after a recount silently replaces the receipt's recorded count (11/13/6) with no disagreement reported. | **BUG-074** (Confirmed); R1.0A |
| Inconsistent metadata — recorded count wrong in both receipt and map, rows correct | C4-02b, C4-02c, D-09 | Receipt and map agree on a row count of 11 (C4-02b/D-09) or 13 (C4-02c) while the file holds 12 rows; exit 0, recount yields 12, summary/inspect report 12; the metadata disagreement is silently ignored and the rows match the reference. Same count-validation gap as BUG-074, but classified **INCONSISTENT_METADATA**, not silent incorrect data. | **BUG-074** (Confirmed); R1.0A |
| Silent incorrect success — SQLite row errors become NULL | C3-03, D-05, L-04, W-04 | Truncated `.maddb` returns 12 all-NULL rows with exit 0 on every data surface (macOS C3-03/D-05, Linux L-04, Windows W-04); SQLite `quick_check` reports malformed/rowid-out-of-order on the same file. | **BUG-075** (Confirmed); R1.0A |
| Silent incorrect success on one surface (HTML); other data surfaces correctly refused | C3-04, C3-05, D-06, D-07 | With corrupted bytes or the result table dropped, `result`, CSV/JSON/json-report exports and `serve` refuse with `E_OUTPUT` (correct), but `mad export --cached --format html` exits 0 with an incomplete 1-page/7-line document (healthy 79 lines/15,210 bytes). The silent outcome is confined to the HTML rendered surface. | **BUG-076** (Confirmed); R1.0B |
| Inconsistent / misleading metadata | C3-04, C3-05, C3-06, D-06, D-07, D-08, L-05, W-05 | `inspect` and `result --summary` report `available:true, rowCount:12` when the row database is structurally damaged, the table is dropped or a column is missing, while row access refuses (`E_OUTPUT`) or, for HTML on C3-04/C3-05/D-06/D-07, succeeds incompletely (BUG-076). D-08 (missing column) and W-05/L-05 are refused by row-consuming surfaces; the misleading metadata is the defect. | **BUG-077** (Confirmed); R1.0B |
| Silent incorrect success — wrong column kind changes CSV representation | C4-03b | Receipt and map both declare the amount column Integer/number while cells are TEXT decimals; exit 0; `result --json` and exact JSON still render `1250.00`, but CSV export emits `1250` (scale lost) with no diagnostic. | **BUG-078** (Confirmed); R1.0B; DESIGN-008 |
| Inconsistent metadata — map scale unvalidated; no observed output change | C4-03c | Changing only the map `dataPercision` 2→0 passes validation (the receipt records no scale); B1 surfaces are unchanged because the document schema scale dominates; map metadata is unvalidated. Same validation gap as BUG-078, classified **INCONSISTENT_METADATA** with no observed output change. | **BUG-078** (Confirmed); R1.0B; DESIGN-008 |
| Explicit legacy / unverified path (healthy rows, unlabeled) | C4-04c | Deleting receipt, committed marker, retained map and telemetry leaves only stable map + `.maddb`; exit 0 returns healthy rows through the documented legacy compatibility path with no unverified label in result/summary JSON. Assessment class EXPLICIT_LEGACY_OR_UNVERIFIED; no incorrect data observed. | **BUG-079** (Confirmed); DESIGN-014; R1.0C/D |
| Silent incorrect success — stripped modern publication returns mutated value | C4-04d, D-10 | The same strip plus row 1001 amount `1250`→`1251` returns `1251.00` with exit 0; summary/inspect report 12; no unverified label. | **BUG-079** (Confirmed); R1.0C/D |
| Silent incorrect success — derived layout reuse | C5-05 | Healthy derived layout cache is reused against damaged authoritative rows; rendered json-report export shows corrupted values and shifted totals for the verified generation. | **BUG-080** (Confirmed); DESIGN-014; R1.0D |
| Inconsistent metadata naming (no new defect) | U1 | Summary reports `Number` while `describe`/receipt report `Decimal` on the healthy baseline. | DESIGN-008 / DESIGN-014 evidence; no new defect |
| Correct refusal under current semantics; decision pending | C5-03 | Missing contributing node row file refuses the root read too (the current receipt validates every node). | DESIGN-014 (invariant semantics decision); no new defect |
| Explicit legacy path — documented supported behavior | C4-07 | Genuine legacy zero-row cache (stable map rowCounter 0 + zero-length row file, no modern metadata) is accepted with exit 0 and no unverified label. | DESIGN-014 (legacy labelling policy); verified control |
| Correctly refused controls | C3-01, C3-02, C4-01, C4-02a, C4-03a, C4-04a, C4-04b, C4-05a, C4-05b, C4-06, C5-06b, C6-03a, L-03, L-06, W-03, W-06 | Missing/zero-length row database, missing/malformed/renamed receipt-and-map, receipt-only row-count mismatch (C4-02a: exit 4 `E_GENERATION` "row count does not match its column map", no fallback), receipt-only type mismatch (C4-03a), missing modern receipt/marker/retained map, pinned-generation removal, and missing `.maddb` during render are refused with `E_GENERATION`; no legacy fallback or substitution; destination sentinels preserved. C4-02a is a verified control, not a BUG-074 failure. | Verified controls; no defect |
| Detected and recovered controls | C5-04a, C5-04b, C5-06a | Damaged or deleted derived `.madac` caches are detected and rebuilt once from pinned rows with identical page structure; authoritative files unchanged. | Verified controls; `MAD_LAYOUT_CACHE.md`, DESIGN-013 |
| Correct controls — generation ownership and pinning | C6-01, C6-02 | Generation ownership, retained/pruned selection, pinning, reviewed selection and explicit refusal without substitution behave as documented; sentinels preserved. | Verified controls; no defect |
| Correct controls — healthy, offline, stable publication | C1-01, C1-04, C1-05, C1-06, D-01, F-01, F-02, T-01, L-01, L-07, W-01, W-07 | Healthy baseline, zero-row publication, repeat-generation byte identity, legitimate source change, byte-stable reads with no SQLite sidecars, lock/pin markers, and zero provider contact on cached reads behave as documented. | Verified controls; evidence for DESIGN-014 |
| Detected and recovered — injected failures and process termination (tested bounds only) | E-01…E-06 | Injected refresh/receipt/retained-map failures, rollback, and interrupted/failed writer/serve/export processes leave prior publications and destinations intact and are reclaimed; **process-termination tests only** (no power-loss/crash/ENOSPC/Windows-handle coverage). | **DEBT-016**; no defect in tested bounds |
| Performance and measurement data | W-08; E/F prototype measurements | Byte stability, deterministic refresh row bytes and prototype verification costs at small/medium/large sizes. | DESIGN-014 (verification timing/performance pending); private R1.0 evidence |
| Research D surface matrix (68 silent successes) and platform confirmations | D-01…D-12; L-01…L-07; W-01…W-08 | Surface-by-surface distribution of the classes above: silent incorrect success on data surfaces, HTML-only success on structural failures (D-06/D-07), inconsistent metadata (D-09), explicit legacy (C4-04), and correct refusals (D-08). Linux and Windows confirm the same classes: L-02/W-02 (content), L-04/W-04 (NULL rows), L-05/W-05 (metadata misleading; row access refused), L-03/W-03 and L-06/W-06 (correct refusals), L-01/W-01 and L-07/W-07 (controls), W-08 (performance). HTML was the only rendered exporter that succeeded on structural failure. | BUG-073…BUG-080 (mapped by class above) |

Additional debt records:

- **DEBT-016** — durability and fault-injection verification stops at
  process-termination and single-filesystem assumptions; OS crash/power-loss,
  ENOSPC/EIO/permission failures, deterministic syscall-boundary crash windows
  (stable map → receipt → marker, prune interruption) and Windows open-handle
  races remain unexercised.
- **DEBT-017** — the repository has no permanent automated acceptance tests for
  published-result content integrity, row-count enforcement, SQLite row-read
  error propagation or rendered-exporter failure completeness; the R1.0
  experiments are private evidence until ported to permanent tests (proposed
  permanent acceptance tests in R1.0 §14).

## 6. Approved directions versus pending decisions

**Owner-approved in R1.0G (this record):**

- D1 graceful failure on confirmed invalid data (§1).
- D2 deferral of the formal compatibility baseline; no baseline designation; no
  new legacy readers/migration infrastructure (§2).
- D3 integrity objective covering accidental corruption, incomplete operations,
  unintended modifications, metadata/publication inconsistencies, generation
  substitution and reviewed identity; authenticity against deliberate
  replacement of data and metadata outside the initial guarantee (§3).
- D4 historical report snapshots recorded as a future product proposal only (§4).

**Pending owner decisions (tracked in `DESIGN_ISSUES.md`):**

- DESIGN-014: receipt v3 field set and version compatibility; canonical logical
  row encoding and its tie to DESIGN-008; cryptographic primitive/dependency
  stance (`MADSHA256` vs accelerated); verification timing/frequency and
  performance budgets; TOCTOU/immutability assumptions and verified-segment
  caching; legacy/unverified surface policy and machine contracts; derived
  layout content-identity policy; authenticity/keying if later in scope; node
  invalidation semantics (root vs node reads); error code/capability additions.
- DESIGN-015: when the storage/field-type architecture is stable enough to
  commit a compatibility baseline, and the supported container/store/receipt/
  field-type/snapshot/migration matrix.
- DESIGN-016: whether and how to pursue user-managed historical report snapshots
  and their format/consent/confidentiality/compatibility rules.
- Existing DESIGN-003, DESIGN-004, DESIGN-005, DESIGN-006, DESIGN-007,
  DESIGN-008, DESIGN-009, DESIGN-010, DESIGN-011, DESIGN-012 remain pending.

**Intended engineering sequence (not blanket authorization):**

1. R1.0A — SQLite read failures and row-count integrity.
2. R1.0B — Schema validation and complete error propagation.
3. R1.0C — Receipt v3 architecture and compatibility specification.
4. R1.0D — Publication content integrity implementation.
5. R1.0E — Pinned verification and durability/performance acceptance.
6. R1.1 — Independent numerical verification.
7. R1.2 — Relational and reporting correctness.
8. R1.3 — Expanded fault injection and recovery.
9. 3E.3C — Field-type and storage architecture.

This sequence is an intended direction recorded by the owner; each stage requires
its own assignment and approvals.

### R1.0A implementation and review-correction status (2026-12-26, merged in PR #140)

Implementation commits `e1e231e37597f53ac5591054db62f62dea875bda`,
`83e382a2921fbb4f8d30da7d5eab34a175bb8a42` and independent-review correction
`28428bc7b602253f9540553e670714d654712ed0` and extraction hot-path
refinement `0696214ccfefc3c041a776246b106d280950abf3` (test-only follow-up
`16ca5985619c1aafe3dae5cd9e00d5269e5d4d21`) on branch
`fix/r10a-sqlite-result-read-integrity` implement the approved R1.0A scope and
were merged in PR #140 at `906a225befdaebda500d3027c7e4480c64779e37` (base
`e850da2ce139c59ddb4949790a5791d705ce2baa`; reviewed branch head
`e5e44be7ca9058ea53a27f323826d6d0c3ffd9ac`). It corrects **BUG-074** and
**BUG-075** by
enforcing the recorded row count against an observed SQLite `COUNT(*)`,
refusing physically inconsistent/truncated row files through the O(1)
page-size/page-count/file-size check, and propagating SQLite open, integrity,
prepare, step, finalize and cell-conversion failures through the shared result
loader, error-aware enumerators, formatter and CLI/`serve` paths. It directly
addresses the load-time and shared-propagation portions of **BUG-076** and
**BUG-077** (rendered exports refuse a failed row walk and roll back layout
bulk inserts; missing table/corrupt count/truncated/count-mismatch results are
no longer reported available by `inspect`/`summary`). No persistent receipt,
document/store, field-type, digest or compatibility format changed.

At the R1.0A merge the remaining open scope was unchanged: **BUG-073**
same-count content binding remains undetected and is not claimed as content
integrity; **BUG-076** needed complete schema/column validation and exhaustive
renderer/native-print checks; **BUG-077** still reported metadata-only
availability for lazy row-conversion failures and schema damage where
`SELECT COUNT(*)` succeeds; **BUG-078** column-kind/scale validation,
**BUG-079** legacy/unverified labelling, **BUG-080** derived-layout content
identity, DESIGN-014 pending decisions, and R1.0B–R1.0E remained separate
approved-stage work. R1.0B below addresses the schema/verification and
propagation scope; **BUG-073**, **BUG-079** and **BUG-080** remain open.
Permanent R1.0A tests are recorded in `DEBT-017`.

The independent-review correction `28428bc7b` additionally: uses the shared
error-aware SQLite cell decoder in both source-acquisition row paths so a
failed conversion aborts acquisition instead of substituting NULL or omitting a
field, with a failed refresh preserving the previous healthy generation and
document; validates recorded row counts from their original integer
representation before lossy conversion in the receipt map, base/fast plist
loader and legacy stable map; consults `sqlite3_errcode` immediately after a suspect
`sqlite3_column_text`/`blob` NULL or zero-length return so zero-length values
stay distinct from OOM extraction failures without redundant hot-path errcode
calls on non-empty values (the OOM branch is source-reviewed, not
deterministically fault-injected under this build's SQLite configuration);
and makes both result enumerators retain the first reported error across later
reads, fast enumeration and close without restarting, duplicate finalization
errors or treating normal exhaustion/early termination as failure. These
corrections do not change the remaining R1.0B–R1.0E scope, persistent formats,
field types or content-integrity claims.

### R1.0B implementation status (2026-12-26; merged in PR #141 at `bef96a590`)

Implementation commits `8e02683c6779974bbe34f839d77f07cf36bb7422` and
`08e946f15d73254049d24455f24951a2f4159a6f`, followed by the independent-review
corrections on `fix/r10b-result-schema-integrity` (`6194f8655`, plus the
docs-only register restoration `24f1b1b06`), implement the approved R1.0B
scope: schema/column/type validation and complete
error propagation through result consumers. The follow-up `08e946f15` accepts
canonical driver/representation type families in the document schema
cross-check (for example a Date schema field over a published String column)
while retaining refusal of Integer vs Decimal/Number/String and Decimal vs
approximate/String contradictions. Independent-review corrections tighten
physical SQLite row identity, scope document schema cross-checks to the query
that produced each result, and make `serve` verification states reflect
actually verified generations rather than identifier matches. They correct
**BUG-076**, **BUG-077** and **BUG-078** within the current receipt v1/v2
format and the limits recorded below; they do not add receipt v3 fields,
row-content digests, new persistent formats, encryption/authenticity claims or
UI redesign. **BUG-073** (same-count content binding), **BUG-079** (owner
legacy/unverified surface policy) and **BUG-080** (derived layout cache
content identity) remain open. Native app UI error/printing paths were
source-audited only, not runtime-exercised for R1.0B.

#### Validation architecture and ownership

Validation is layered so logical result rules remain independent of SQLite
storage details:

- **Logical column-map validation (MADFoundation, `MADDataTable.m`):** every
  loaded map must have non-empty unique string `columnKeys` matching the
  column metadata count and exact key set; each entry needs a non-empty unique
  `identifier`, known `MADDataType` value (`0..24`, excluding the enum gap 4),
  optional string display names, integer `dataPercision` (non-negative,
  `<= 38` for Decimal/Number, otherwise `<= INT_MAX`) and integer `nativeType`.
  Malformed maps fail with `MADDataTableErrorDomain` code `-8` before any
  column object is constructed.
- **Federated result acquisition (`MADDataTableFast.m`):** after the R1.0A
  physical row-file and observed-count checks, the expected row table
  (`t<tag>`) must exist as an ordinary rowid SQLite table, declare exactly
  the mapped ordinary columns in order, and use a declared type compatible
  with each logical type. Column map identity/locator fields (`tag`, row
  database name) must be well-typed. A zero-column map with observed rows is
  refused. Empty historical zero-row row files remain accepted where the
  document/map is a legacy zero-row cache; there is no physical schema to
  inspect in that representation.
- **SQLite physical schema and cell validation (`MADDatabaseSqlite3.h/.m`):**
  `+verifyResultTableSchema:tableName:columnNames:logicalColumnTypes:error:`
  performs metadata-only `PRAGMA table_xinfo`, `PRAGMA table_list` and
  `sqlite_master` inspection (never row values). MAD result readers address
  rows through unqualified `rowid`/`ROWID`, so the object must be an ordinary
  rowid table: views, virtual tables, shadow tables and `WITHOUT ROWID` tables
  are refused; generated virtual/stored columns and hidden columns are refused
  through `table_xinfo`; explicit physical columns named `rowid`, `_rowid_`
  or `oid` (ASCII case-insensitive) are refused because they shadow SQLite's
  identity aliases. An ordinary row table with `INTEGER PRIMARY KEY` (rowid
  alias), non-integer/composite key, or `STRICT` remains supported, as do
  historical declared-type representations and zero-row ordinary tables. A
  legitimate user-facing logical column named `rowid` maps to a physical
  `c<hash>` result column and is unaffected. Table/column/row-identity/type
  failures map to `MADDatabaseSqlite3ErrorRowSchemaMismatch` (4789); missing
  table remains `MADDatabaseSqlite3ErrorExecuteFailed` with `no such table`.
  The shared error-aware decoder checks each cell's SQLite storage class
  against the logical type and refuses contradictions as
  `MADDatabaseSqlite3ErrorValueUnrepresentable` (4786, CLI `E_OUTPUT`).
  Unknown/Null columns remain permissive; temporal values accept canonical
  TEXT and historical numeric epoch storage; binary accepts BLOB; Geometry
  accepts TEXT/BLOB; SQL NULL is valid for every logical type.
- **Query-scoped document cross-check (`MADDocumentExecution.m`,
  `MADReportExportSource.m`):** loaded result metadata is compared only with
  schema fields declared by the query that produced that result. Query
  identity is explicit: generation root `0` resolves the report root query
  (composed root or ordinary default query), and a positive node identifier
  resolves that node query's declared fields. Composing query outputs resolve
  by their output keys; ordinary/leaf query fields resolve by their exact
  driver field identifiers (including driver dialect quoting and legacy forms).
  A known schema logical type must be compatible with the result column's
  logical type. Canonical driver/representation families are accepted
  (temporal schema types with String/temporal columns; Bit with
  Bit/integer/Number; integer width families; Float/Double/Number approximate
  families; Decimal under legacy schema Number; text families String/VarChar/
  Set; Enum with text/integer; Geometry with String/binary; Blob/Image with
  binary), while Integer vs Decimal/Number/String, Decimal vs approximate/
  String and unrelated families are refused. For Decimal and Number columns
  whose query schema field declares a positive `decimals` scale, the map's
  `dataPercision` must equal it. Independent composition nodes with identical
  physical identifiers/source aliases (for example two `amounts0.amount`
  projections with different schemas) each resolve against their own query
  declaration; a node identifier absent from the document definition fails
  closed. Ambiguous identifiers within one query or undeclared scale
  (`0`/unknown) are not guessed and remain DESIGN-014/DESIGN-008 gaps.
  Failure maps to `MADDocumentExecutionErrorNotVerified` and CLI
  `E_GENERATION`; the loaded table is closed and no result is installed.
- **Consumers:** `inspect`, `result --summary`, `serve node-result`,
  reviewed-generation selection and shared headless exporters use this engine
  load path, so schema/scale failures refuse before reporting availability or
  reading rows. Native viewer error/printing paths share the engine source but
  were source-audited only for R1.0B, not runtime-exercised. No duplicate
  CLI/serve/export schema validator was added.

#### Authoritative metadata and verification matrix

| Property | Authoritative source(s) | R1.0B verification | Remaining limitation / dependency |
|---|---|---|---|
| Expected result table identity | Map `urlFastCache` + `tag`; receipt `rowFile`/`columnMapFile`; SQLite `PRAGMA table_xinfo`/`pragma_table_list`/`sqlite_master` | Map encodes a string row name and unsigned integer tag; receipt names/map locator must agree; mapped object is an ordinary rowid table: views, virtual/shadow tables and `WITHOUT ROWID` rejected; generated/hidden columns rejected; explicit physical `rowid`/`_rowid_`/`oid` aliases (any case) rejected; `INTEGER PRIMARY KEY`/ordinary rowid tables accepted; row database path resolved read-only | Receipt v1/v2 does not bind the table `tag` independently; a tampered `tag` pointing to another same-schema table in the same file is not distinguishable without a receipt field (DESIGN-014) |
| Column identity and order | Ordered `columnKeys` and per-column metadata; receipt column order; SQLite `PRAGMA table_xinfo` | Non-empty unique keys; metadata count/key set equality; unique identifiers; physical ordinary column names (`hidden` = 0) and order must match map exactly | Duplicate logical identifiers in a legacy cache are refused rather than repaired; no schema migration is attempted |
| Names/identifiers and display metadata | Map `identifier`, `fieldName`, `caption`; document query outputs | Non-empty string identifier; optional string display names; unknown extra metadata keys refused; document output keys resolve unambiguous fields | Map `name` field and document display captions are informational; not compared for equality |
| Logical types | Map `type`; receipt `type`/`encoding`; query-scoped document schema field type | Known `MADDataType`; receipt↔map type/encoding agreement; physical declared type compatibility; query-scoped document schema type-family cross-check (temporal/Bit/widths/approximate/text/enum/geometry/binary compatibility; Decimal under legacy Number allowed) | When a result column identifier cannot be resolved to a declaration on its own query, or is ambiguous within that query, logical type cannot be independently confirmed (DESIGN-014) |
| Physical SQLite storage/affinity | Writer `sqlite3NativeType` mapping; historical canonical types | Declared types accepted: Integer family `INTEGER`; String/temporal/Geometry/Unknown/Null `TEXT`; Blob/Image `NONE`, `BLOB` or empty; Float/Double `REAL`; Decimal `TEXT MAD_DECIMAL`, historical `TEXT` or `NUMERIC`; Number `NUMERIC`. Cell storage classes checked at decode (SQL NULL always valid; Integer→INTEGER; String→TEXT; binary→BLOB; Float/Double→REAL/INTEGER; Number→INTEGER/REAL; Decimal→TEXT/INTEGER/REAL; temporal→TEXT/REAL/INTEGER; Geometry→TEXT/BLOB) | SQLite dynamic typing permits text/real in Integer-affinity columns; cell checks are authoritative at read time and are not a byte-level scan. Zero-row legacy empty row files have no physical table to inspect |
| Nullability | Map `isNotNull`/document schema (metadata only) | SQL NULL accepted for every logical type; no row-content nullability validation is claimed | Map nullability constraints are not enforced against stored rows; not a structural schema failure |
| Numeric precision/scale and logical classification | Map `dataPercision`; query-scoped document schema field `decimals`; logical type | Scale must be non-negative integer (≤38 for Decimal/Number); map scale must equal the positive scale declared by that result query's schema field (independent composition nodes are checked separately); Integer vs Decimal/Number/String type changes refused even when map/receipt/table agree | Receipt v1/v2 contains no scale or precision field; a document scale of `0`/undeclared, an unresolved result identifier, or an ambiguous within-query key cannot distinguish an alternative scale; NUMBER vs DECIMAL schema mapping for historical documents is limited to the documented revision-5 legacy allowance |
| Recorded/observed row counts | Receipt `rowCount`, map `rowCounter`, SQLite observed count | R1.0A count enforcement remains in force; receipt↔map agreement; empty-map/non-zero-row refusal | Count is not content; same-count row changes remain undetected (BUG-073) |
| Composition root/node identity | Receipt root `generation` and per-node `generation`/map/row files; query identifier mapping | Reviewed generation selection verifies the token belongs to the requested root/node; wrong-node requests refuse and preserve destinations; schema/scale/cell checks resolve each result against its own node/root query; a receipt node identifier absent from the document definition fails closed | A node's table `tag` is not independently bound in the receipt; an invalid root refuses ordinary node selection (fail-closed publication unit) while a reviewed valid node can be exported independently |
| Publication generation identity | Receipt v1/v2 fields, definition SHA-256, parameter bindings, map/row file agreement; serve verification provenance | Existing receipt checks; reviewed export verifies definition fingerprint and retained row file existence; serve labels `verified` only for generations this session actually verified through receipt/retained-map installation or a committed publication, retains the reviewed manifest/pins across a newer publication, labels session-owned results `session` and stable-map compatibility results `legacy`, and fails closed on unknown/unverified modern results instead of returning successful `invalid` data | Row content is not bound; in-memory pinned results are validated when selected, not revalidated against subsequent disk tampering (TOCTOU) until reselection (R1.0D/E); stable-map legacy results retain legacy policy (BUG-079) |
| Content integrity | No receipt field | Never claimed: additive verification object always reports `content: "not-checked"` | Same-count modification, byte-level corruption inside an apparently valid row database, and authenticity remain BUG-073/DESIGN-014 scope |

#### Verification-state contract

Metadata-oriented outputs add an additive object; existing fields, exit
semantics and machine protocol versions are unchanged:

```json
"verification": { "structure": "verified", "rows": "not-read", "content": "not-checked" }
```

`structure` is `verified` (modern receipt + retained map + physical schema
agreement actually verified by this reader/session), `legacy` (pre-receipt
compatibility read), `session` (session-only result owned by the private
session cache), `invalid` (confirmed structural/schema/scale failure or
invalid receipt), `unavailable` (parameterized/declaration failure preventing
selection) or `none` (no result). A verification label is never inferred from
an identifier match alone: `serve node-result` keeps a reviewed manifest and
its pinned generations across a competing publication (including nodes not
yet installed), reports the reviewed generation's publication time, recognizes
session-owned previews even while an on-disk receipt exists, keeps legacy
results `legacy` when a newer publication appears, and refuses unverified
modern results instead of returning a successful response whose structure is
`invalid`. `rows` is `read` only after required row reads complete, otherwise
`not-read`. `content` is always `not-checked` until a receipt v3 content-binding
contract is approved. `inspect` and `result --summary` are metadata-only
(`rows: not-read`); functional `result` reads imply rows were read;
`serve node-result` distinguishes summary (`not-read`) from full rows (`read`);
`export` output remains unchanged. A schema/structural failure never yields
`available: true` or a usable `rowCount`; a lazy cell-conversion failure is
reported as structurally verified metadata with rows not read, and the failed
row read refuses with `E_OUTPUT` without claiming validation.

#### R1.0B verification evidence

- **Fresh baseline before R1.0B (historical):** on merged master `906a225be`
  the controlled experiment matrix reproduced BUG-078 (C4-03b accepted;
  cached CSV `1250` vs `1250.00`; C4-03c map scale accepted; declared REAL,
  missing/unexpected/reordered columns, legacy duplicate identity and unknown
  type accepted), BUG-077 (missing column and lazy invalid UTF-8 summary gave
  exit 0/`rowCount:12` with no verification state) and BUG-076 composition
  matrix accepted node scale/type corruption; healthy controls matched
  independent values. The original 273-check CLI suite on the unchanged base
  binary recorded **129 passed, 144 failed** (`logs/permanent-base.log`; all
  new refusal/verification assertions failed while healthy value controls
  passed).
- **Initial candidate implementation (`8e02683c6`/`08e946f15`, historical):**
  the 273-check CLI suite recorded **273 passed, 0 failed** on the clean
  macOS Release candidate and Linux runtime image; Apple `MADSqlite3` 204/5
  skipped, `MADFoundation` 283/1 skipped, `MAD` 1,038; Linux build 135/135
  and runtime verify 58/0 (MADSERVE 493/0); targeted Apple/Linux ASan+UBSan
  clean; paired 331,603-row Release measurements showed metadata-only
  +0.8–1.1 ms for ordinary operations and no material change to refresh,
  export or SHA-256 outputs. These results predate the independent-review
  corrections and do not verify them.
- **Independent-review correction baseline (`7ce24f500`):** experiments on
  the reviewed HEAD reproduced the non-ordinary SQLite row-identity bypasses
  (WITHOUT ROWID, generated virtual/stored and explicit rowid-alias columns
  accepted as verified; rendered detail/output inconsistency), the
  document-wide same-alias composition bypass (wrong-scale/wrong-kind node
  metadata accepted because ambiguous declarations were dropped), and the
  `serve node-result` state defects (reviewed/legacy results mislabelled
  `invalid` while returning success and rows; reviewed publication times lost
  after a competing refresh). Healthy controls and independent expected values
  passed before and after; raw logs are retained in the private R1.0B evidence
  directory.
- **Corrected verification (independent-review commits):**
  `CLI/Tests/run-result-integrity-r10b-tests.py` now has **457 checks**
  covering healthy/zero/all-NULL/mixed/exact-edge controls, legacy labels,
  physical row-identity/generated/virtual/explicit-alias rejection and healthy
  `INTEGER PRIMARY KEY`/historical/logical-`rowid` controls, query-scoped
  same-alias three-leaf composition node mutations/swaps, and deterministic
  `serve` verified/session/legacy/reviewed/competing/missing/invalid/
  corrupt-receipt states with destination preservation; it passes **457/0**
  locally on the corrected Apple CLI. Apple/Simulator framework suites,
  Linux full source build/verify/runtime CLI, Windows native build/targeted
  suites/compiled CLI, targeted ASan+UBSan and paired performance
  measurements at the final corrected clean commit are recorded in the
  private R1.0B engineering review and PR artifacts, including exact suite
  totals, revisions and any skips/limitations. Native app UI error/printing
  paths are source-audited only and were not runtime-exercised for R1.0B.
- **Engine tests (Apple/Linux/Windows copies):** logical map validation
  (`MADDataTableRegressionTests`), storage-class/schema/row-identity
  verification including WITHOUT ROWID, generated/hidden columns, virtual/
  shadow tables and explicit rowid aliases (`MADDatabaseSqlite3ResultValueTests`,
  `MADDataTableFastSelectTests`), COUNT aggregate type correction
  (`MADQueryCacheAggregateFunctionTests`), and CLI process coverage for
  grouped rendered aggregates/suppression/zero-row/late errors, composed
  root/node query-scoped schemas/pins/offline recovery and serve
  verification-state provenance. Exact suite totals and platform results are
  recorded in the private R1.0B engineering review and PR evidence.

#### Known limitations and design dependencies

- Receipt v1/v2 records no precision/scale or nullability; scale validation is
  bounded to positive scales declared by the result's own query schema field.
  A result column identifier not resolvable to that query's declaration, or an
  ambiguous key within one query, is not guessed and remains a documented
  DESIGN-014/DESIGN-008 gap. Receipt v3, canonical content binding, pinned
  revalidation and TOCTOU policy remain owner decisions.
- The physical schema check is O(1) metadata plus the existing single count
  query; row storage-class validation is lazy per cell read and never adds an
  unconditional full row scan to `inspect`/`summary`. No performance budget
  was waived; paired measurements are recorded in the engineering review.
- Native app UI paths were source-audited only, not runtime-exercised for
  R1.0B. Native UIKit direct printing cannot abort a system print job once
  UIKit starts drawing pages; the renderer records the error and reports it in
  the print completion alert, while the source-audited share-sheet PDF
  provider buffers, checks failure and removes the partial PDF. The exact UI
  gap is recorded in `UI_COVERAGE.md` UI-095; source-audited macOS and Windows
  preview paths clear/refuse on failure and print only rendered pages. No
  broad native printing redesign is authorized.
- Content integrity is not established; **BUG-073**, **BUG-079**, **BUG-080**,
  DESIGN-014 and stages R1.0C–R1.0E remain separate work.

### R1.0C architecture status (2026-12-27, design branch `design/r10c-result-publication-integrity`, not merged)

R1.0B is merged: PR #141 merged at `bef96a590` (tested production commit
`6194f8655`, final head `24f1b06` differing only in the `BUGS_FIXED.md`
history restoration). The R1.0C assignment produced no production source,
test, API, persistent format, dependency, CI, skill or `TODO.md` change. It
delivered the proposed specification
[`MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md)
and private R1.0C evidence retained outside the repository.

The proposal: documents the publication/consumption lifecycle and confirms
that no MAD reader, index creation or maintenance path writes a published
generation (row bytes are finalized at `endBulkInsert` commit; readers open
read-only; no sidecars observed); defines a strict receipt **v3** with an
explicit `publication.state`, `rowStorage` format/version, required
capabilities, per-entry whole-file `sha-256` digests and exact byte lengths for
row databases and retained column maps, ordered column identity/type/encoding
and optional authoritative scale (precision/nullability deferred to
DESIGN-008/3E.3C), root/node entries, and a `madPublication` map marker for
v3; recommends whole-file SHA-256 over finalized bytes (option A) over
canonical logical, segmented/chunk and hybrid alternatives; specifies a shared
verified-reader contract, per-operation verification timing, reuse and
invalidation, verification states, root/node semantics decision, legacy/
unverified policy proposal and indistinguishable stripped-modern limits; and
defines derived-layout content identity and verified render reads for BUG-080.
Bounded cross-platform prototypes measured MADSHA256, CommonCrypto/OpenSSL/
BCrypt SHA-256, read-only SQLite access and existing CLI costs on small,
331,603-row, ≈100 MiB and ≈1 GiB synthetic results (private evidence;
curated PR artifact). Key measurement findings: platform-accelerated SHA-256 is
~2.9–3.1 GB/s on Apple/Linux M4-class hardware and ~290–330 MB/s on the
Windows Broadwell workstation (no SHA extensions); portable MADSHA256 depends
strongly on build optimization (~415 MB/s optimized vs ~70 MB/s at `-O0`,
matching the historical R1.0 number), and current Linux/Windows product build
flags compile framework code at `-O0`, so accelerated backends are recommended.
Receipt v3, verification policy, legacy policy, layout identity and the
proposed error/machine contracts remain **proposals awaiting owner approval**
(§11 of the design). BUG-073, BUG-079 and BUG-080 remain open; new follow-ups
are `BUG-081`, `BUG-082` and `DEBT-018`/`DEBT-019`.

### R1.0C independent architecture review reconciliation (revision 2, 2026-12-27, design branch `design/r10c-result-publication-integrity`, not merged)

The independent architecture review of design HEAD
`d1e107469aa7d9325e382be17a794b7caab3f17d` accepted the fundamental direction
(whole-file SHA-256 content binding, private results, verified-reader
ownership, receipt authority, metadata integrity, historical categories,
per-consumed-entry layouts and staged delivery) and required architectural
corrections. Revision 2 of
[`MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md)
implements them as **proposed design only** and changes no production source,
test, API, persistent format, dependency, CI, skill, AGENTS or `TODO.md`:

- **Identity model (§1):** separates report document, saved document revision
  (`documentRevisionSha256`), execution-affecting definition
  (`executionDefinition`), execution context, execution/run
  (`execution`/`executedAt`), publication (`publicationId`/`publishedAt`),
  result generations, content identity, layout identity and historical
  snapshot; identity/ownership matrix and rules (parameters select input, not
  execution/authorization; repeated identical executions may differ).
- **Private execution and future centralized boundary (§2):** current cache/
  permissions/namespace/parameter-key behavior separated from the proposed
  private-by-default owner-only store and opaque local
  `MAD-EXECUTION-CONTEXT-V1` binding; scenarios cover network/shared roots,
  two OS users, same-user DB account/profile changes, identical parameters
  with different permitted data, automation service accounts, RDP/multi-user,
  future server-managed execution and explicit distribution; no implicit
  sharing/refresh/substitution; offline reads do not detect later permission
  changes; proposed explicit sharing/snapshot boundary; no server/scheduler/
  enterprise authorization build. New `BUG-083` records observed `0755`/`0644`
  cache permissions; `DESIGN-017` records private-context decisions.
- **Verified-result ownership and file identity (§3):** reproduces the
  Engineering Director pathname-replacement defect on macOS/Linux and records
  Windows handle/share/in-place behavior; adds engine-owned verified-result
  lifetime (pins, verified fd/map bytes, connection factory, leased
  enumerators, invalidation/epoch/release, no pathname reopen inheriting
  verified status), compares descriptor-bound/connection/identity/snapshot/VFS
  approaches with guarantees/detected/outside-scope limits and deterministic
  acceptance cases.
- **Commit authority and lock discipline (§4):** receipt atomic durable
  replacement is the v3 commit point; stable map/format marker/telemetry/prune
  are auxiliary and never roll back a confirmed commit; distinguishes
  before-commit, failed rename, replacement succeeded with failed durability
  confirmation (indeterminate/possibly committed), confirmed commit and
  maintenance failures with full failure-state table/recovery/cancellation;
  expensive digest/preparation happens outside the short publication lock
  under leases/ownership with precondition revalidation (default 30 s lock
  timeout, ~3.7 s/GiB Windows measurement) and disclosed residual writer
  limits; DEBT-016 remains deferred with no unmeasured power-loss claim.
- **Receipt metadata integrity and associations (§5, §8.1):** corrects
  `publishedAt` classification (used by `MADCLICheckResultAge`); distinguishes
  `publishedAt` commit time from `executedAt` data freshness; adds
  `metadataSha256` (canonical serialization excluding self, domain-separated),
  `publicationId`, execution/document/definition/context fields and per-entry
  `queryIdentifier`; map markers include publicationId/entryGeneration/
  queryIdentifier/receiptVersion; whole-receipt semantic validation covers
  timestamps, node completeness/swaps, substituted generations, map/column/
  count/SQLite associations; accidental-vs-coherent boundary/valid metadata
  changes tested in a private semantic prototype.
- **Schema/examples (§5.7):** proposed schema
  [`MAD_RECEIPT_V3_SCHEMA.json`](MAD_RECEIPT_V3_SCHEMA.json); four complete
  synthetic examples (ordinary, parameterized, composed, zero-row) validated
  with `jsonschema` 4.26.0 (4/4 positive; 14/14 schema negatives rejected);
  private semantic experiment 60/60 cases including coherent-rewrite
  boundaries, stale auxiliary maps and duplicate JSON keys. Experiments are
  private, not repository/production tests.
- **Verification states and delivery (§6):** explicit `discovered`,
  metadata-validated, structure-validated, content-unchecked/verifying/
  verified/invalid, unsupported, context-incompatible, cancelled and
  unverified-historical states; `available` only after structure validation
  with declared-vs-observed rowCount; metadata-only never implies content
  verification; no data output before initial content verification; atomic
  file destinations vs non-retractable streaming stdout (existing JSON atomic
  helper, current format behavior and optional staged mode), buffered serve
  responses, printing limitations, exit codes preserved.
- **Saving/editing/promotion (§7):** investigates
  `restampReceiptAfterSaveFromDigest:toDigest:error:` and records
  `BUG-084` (Investigate: committed receipt mutation, MADQL `RptqMADQL*`
  revision tracking gap, incomplete `MAD-ROW-SEMANTICS-V2` coverage); v3
  receipts immutable/no restamp; execution-definition compatibility separated
  from whole-file revision/provenance/freshness; change-classification table
  (presentation vs query-layer/parameter/source/effective DB/relative path/
  composition); promotion preserves execution provenance or refuses; Save As
  does not transfer results; conservative unproven-equivalence policy.
- **Historical categories/compatibility (§8):** working/session result,
  managed published result and explicitly preserved historical snapshot;
  detached requirements for `DESIGN-016` (definition/layout revision,
  provenance, original execution time, entries/content identity, field/storage
  versions, confidentiality, optional rendered artifact, user retention/
  deletion, explicit sharing, offline zero-provider read-only, no cache copy/
  local keys), proposed `UI-115`; labelled read-only legacy recovery/explicit
  acknowledgement, unattended refusal, confirmed invalidity non-overridable,
  v1/v2 retained read compatibility without permanent baseline, no migration.
- **Derived layouts/field contracts/parameter UX (§9):** layout v2 binds the
  actual consumed root/node entries' content identities and verification
  class (root-only binding cannot authorize node reuse; unverified layouts
  never gain verified status); separate receipt/row-storage/logical-field/
  layout/snapshot version boundaries; scale now/precision/nullability/temporal
  semantics via future capabilities/versioning, no speculative fields;
  `UI-027` records required native interactive refresh-time parameter entry,
  shared declarations with CLI/serve/future scheduling, visible safe parameter
  context and no silent relabelling (no GUI implementation).
- **Roadmap/decisions (§10–§12):** D1 digest component independent; D2 read
  contract/ownership; D3 verified consumption/delivery/save/privacy; D4
  writer/commit/activation only after required readers safely consume v3
  (temporary test gate only, activation removes v1/v2 emission, no permanent
  dual-write); D5 layout; D6 native UI; R1.0E acceptance; expanded objective
  acceptance tests and diagrams; decisions remain pending (design §11).

New/updated records: `BUG-083`, `BUG-084`; `DESIGN-008/014/015/016/017`;
`DEBT-016/017` notes; `UI-027/104/114/115`. BUG-073/079/080 remain open;
R1.0B merged record above remains authoritative. The private architecture
report contains the separate independent-review reconciliation section and
raw evidence index.


### R1.0D1 implementation status (2026-12-27, branch `feat/r10d1-streaming-sha256`, not merged)

PR #142 merged the R1.0C architecture at `f5aebeb0b`; R1.0D1 is based on that
revision. R1.0D1 implements the shared streaming SHA-256 infrastructure and
applies the Engineering Director's design clarifications in the same change;
it does not activate receipt-v3 writing/reading or change existing publication,
SQLite row or cache behavior.

- **Component:** `MADFoundation/Source/MADStreamingSHA256.{h,m}` exposes
  `MADStreamingSHA256` (bounded 1 MiB descriptor streaming and incremental
  updates, checked `uint64_t` byte counts up to 2^61-1 bytes, cancellation
  polling, sticky structured errors in `com.everydayapps.mad.sha256`, one-shot
  finalization, caller-owned descriptor offset/close contract with no reopen of
  pathnames, Windows raw-binary descriptor reading). Failure recording is
  unconditional even when callers pass `error:NULL`; every terminal failure
  preserves the first error/byte count and prevents later bytes, digests or
  released-backend re-entry. On Windows the underlying OS handle is read with
  `ReadFile()` regardless of the CRT `_O_BINARY`/`_O_TEXT`/`_O_WTEXT`/
  `_O_U16TEXT`/`_O_U8TEXT` mode; CRT translation is never applied and the CRT
  mode is never changed. Exclusive descriptor access and non-reentrant
  cancellation-block rules are documented in the public header. Backend
  selection is fixed at initialization: CommonCrypto on Apple, OpenSSL EVP on
  Linux builds compiled with `MAD_HAVE_OPENSSL_EVP` (the existing repository
  static OpenSSL linked to `madfoundation`; no new third-party dependency), CNG
  BCrypt on Windows, and the existing portable `MADSHA256` implementation
  otherwise. An initialization or processing failure never falls back or
  retries on another backend. Existing `MADSHA256` and its consumers are
  unchanged.
- **Permanent tests:** `MADFoundation/MADFoundationTests/MADStreamingSHA256Tests.m`
  (XCTest), `Linux/Tests/MADStreamingSHA256Tests.m` and
  `Windows/Engine/Tests/MADStreamingSHA256Tests.m` cover published known-answer
  vectors, empty/single/multi-block/padding-boundary lengths, embedded zero
  bytes and binary data, chunk-boundary equivalence, accelerated/portable
  equivalence, independent Python/OpenSSL-derived expected digests, expected
  length/truncation/extra-byte handling, short-read pipes, read failures,
  cancellation and sticky failure (no partial digest), descriptor offset and
  caller ownership, concurrent independent instances, a 4 MiB generated stream
  and an opt-in 4 GiB + 1 byte generated boundary (`MAD_SHA256_LARGE_TEST=1`,
  bounded memory). Independent-review regression coverage adds terminal
  failure with `error:NULL` (two-chunk cancellation, immediate/zero-length/final
  poll cancellation, over-limit rejection, alternating error outputs, both
  backends), deterministic update/finalization backend failure injection via an
  isolated test subclass, and Windows binary/text/wide mode raw hashing with
  mode, translation, shared offset, success, rejection, read-failure and pipe
  preservation.
- **Verification (independent-review corrections, final branch tree; final-head
  verification and CI recorded in the PR evidence):** regression tests failed
  against reviewed production code `53c444cb` on Apple/Linux/Windows (64
  assertions each) before the corrections. After correction, iOS Simulator full
  `MADFoundation` suite 302 tests / 0 failures / 2 skips (new class 19 tests /
  1 opt-in skip); ASan+UBSan and TSan runs of the new class on iOS Simulator 19
  tests / 0 failures (1 opt-in skip); Linux product `MADStreamingSHA256Tests`
  19 tests / 914 checks / 1 opt-in skip and 919 checks with the 4 GiB opt-in;
  Linux ASan+UBSan 19 tests / 914 checks / 0 failures (MRC test coverage with
  leak detection disabled); Windows native engine build 136 executables / 0
  failures; Windows suite 19 tests / 1174 checks normal and 1179 checks with
  the 4 GiB opt-in; smoke passes. Tier 0 docs, links, registers,
  localization and source-list checks pass.
- **Benchmarks (compiled component harness, raw JSON in private evidence):**
  warm-cache medians (macOS Release -Os framework with CommonCrypto; Linux
  product Debug `-O0` with OpenSSL EVP; Windows product `-O0` with CNG BCrypt):
  1 GiB 366 ms / 346 ms / 3,691 ms platform and 2,621 ms / 15,507 ms /
  68,230 ms portable; 20.4 MB ledger 6.7 ms / 6.8 ms / 95.9 ms platform and
  49.8 ms / 291 ms / 1,329 ms portable (Windows first passes show CPU warm-up;
  steady samples 67.5 ms platform / 1,295 ms portable match R1.0C's 69.3 /
  1,298 ms). Optimized comparison builds match R1.0C portable measurements
  (Linux `-O2` 1 GiB 3,504 ms vs 3,512 ms; Windows `-O2` 6,433 ms vs
  6,490 ms). Peak RSS is flat across input size (~9 MB macOS, ~22–25 MB Linux,
  ~19–21 MB Windows including GNUstep/runtime baseline); digests are identical
  across backends/platforms for all deterministic fixtures. Cancellation at
  100 MiB/10 ms returned `cancelled` with no digest in ~10 ms platform and
  ~10–67 ms portable (one 1 MiB chunk granularity). Cache-bypass hints were
  best-effort on Linux (1 GiB 847 ms vs 346 ms warm); macOS `F_NOCACHE`
  measurements matched warm after the file had been cached and are not claimed
  as cold-cache; Windows cold-cache was not measured and is explicitly
  unclaimed. Focused Windows product remeasurement after replacing
  `_read()` with non-mutating `ReadFile()` preserved steady-state performance
  (331k platform ~67.5 ms / portable ~1,302 ms; 100 MiB platform ~360 ms /
  portable ~6,649 ms; 1 GiB platform median ~3,633 ms) and identical digests;
  no full benchmark campaign was rerun because the incremental hash hot path
  did not change.
- **Design clarifications (revision 3, proposal only; not approval):**
  canonical JSON/`metadataSha256` and single-LF receipt bytes (§5.2); opaque
  `MAD-SOURCE-IDENTITY-V1` sources reconciled across §2.3/§5.3/schema/examples
  with raw endpoint/account/parameter persistence forbidden; commit-attempt
  `publishedAt`/checksum finalization under the lock after revalidation and
  maintenance identity revalidation before auxiliary writes (§4.2–§4.5);
  per-adapter new-connection verified-result proof/fallback and mandatory
  replacement-after-digest-before-SQLite-open test (§3.3–§3.6); D4 activation
  prerequisites including safe rendering/layout bypass, native invalid-result
  withdrawal/refusal, BUG-083 storage remediation and BUG-084 Investigate
  (§9.1, §10.1). Updated schema/examples validated 65/65 (4 schema positives,
  17 negatives, 44 semantic cases) with independent Python and Node canonical
  serializers recomputing all example checksums; composed/zero-row checksums
  preserved; no production receipt validator/reader/writer was implemented.
  `BUG-083`/`BUG-084` remain open/Investigate; `DESIGN-014`/`DESIGN-017` notes
  updated; `UI_COVERAGE` has no new user-facing capability (intentionally
  internal infrastructure).


### R1.0D1.5 architecture decisions and receipt conformance assets (2026-12-27, branch `feat/r10d15-adr-conformance-fixtures`, not merged)

PR #143 (R1.0D1 streaming SHA-256 component and revision-3 design
clarifications) is merged into master at `34c35e383`; this branch is based on
that revision. R1.0D1.5 is documentation, register and fixture-only work; it
does not implement receipt v3 parsing/emission, publication or cache changes,
new SHA-256 behavior, `BUG-083`/`BUG-084` remediation, snapshots, CI or GUI
changes.

- **Architecture Decision Records:** `docs/project/decisions/` establishes
  `README.md`, `template.md` and `ADR-0001`–`ADR-0009` preserving accepted
  architectural directions, alternatives, compatibility implications and
  enforcement separately from pending `DESIGN_ISSUES` and normative specs.
  Approved direction, proposed implementation details, implemented behavior and
  deferred decisions are distinguished; accidental-integrity limits and
  unapproved receipt v3/historical compatibility are stated explicitly.
- **Conformance assets:** `scripts/conformance/` adds independent receipt v3
  revision-3 fixtures (`fixtures/receipt-v3/`) and
  `receipt_v3_conformance.py` with `receipt_v3_conformance_test.py`. Four
  complete published examples carry fixed payload/checksum-input/canonical-file
  bytes (base64, length, SHA-256) and expected `metadataSha256`; 55 receipt
  cases cover schema/digest/semantic expectations; 40 canonicalization vectors
  plus 4 receipt-file framing vectors separate layers 1–5; integration
  expectations for same-count row substitution, retained-map substitution and
  the coherent-rewrite boundary are explicitly pending R1.0D2–D4. The checker
  is standard-library only with an optional `jsonschema` Draft 2020-12
  cross-check, read-only, and never regenerates expected values. Fixture and
  schema `.gitattributes` `-text` rules keep exact bytes deterministic across
  Windows `core.autocrlf` checkouts.
- **Verification recorded on this branch:** independent standard-library
  Python and Node.js canonical serializers agreed with all four published
  example checksums without changing any example; all 593 stdlib checks (652
  with optional `jsonschema` 4.26.0 cross-check) and 14 unit/mutation tests
  pass on macOS; Linux container (`mad-linux:phase-b`) passes 593 checks and 14
  tests and matches all 112 fixture SHA-256 values; Windows 11 (Python 3.13.17,
  Git 2.56.1) passes 593 checks and 14 tests both in an extracted tree and in a
  `core.autocrlf=true` cloned checkout with matching 112 fixture SHA-256 values;
  eight temporary fixture/expected-value mutations were all detected and the
  committed fixture tree hash was unchanged. Tier 0 docs, links, registers,
  site-facts, localization, source-list, versions and skills checks passed.
- **Engineering guidance and registers:** optional-diagnostic/state-transition
  principle recorded in `AGENTS.md`, `ENGINEERING_PRINCIPLES.md` and
  `MAD_ERROR_AND_NULLABILITY.md` with the PR #143 correction; lightweight
  compatibility-sensitive review added to `mad-engineering-review`; new
  `DEBT-020` (documentation-only CI optimization constraints) and `DEBT-021`
  (bounded optional-NSError/state-transition review). Neither debt entry
  authorizes remediation. `DESIGN-008`/`014`/`015`/`016`/`017` remain pending;
  no new user-facing capability (UI coverage disposition: intentionally
  internal documentation/fixture work).


### BUG-083 owner-private managed result storage (2026-12-27, branch `fix/bug083-private-result-storage`, in review)

The BUG-083 assignment implements the filesystem ownership/privacy portion of
the private-results direction in ADR-0004. It does not implement receipt v3,
execution-context binding (`MAD-EXECUTION-CONTEXT-V1` remains proposed under
DESIGN-017), explicit sharing, historical snapshots or a new document/cache
format. Implementation status is in review on the branch until merged; the
fixed-bug record is in [`../registers/BUGS_FIXED.md`](../registers/BUGS_FIXED.md).

- **Shared boundary.** `MADFoundation/Source/MADPrivateStorage.{h,m}` owns
  creation, validation, safe tightening and private atomic write/copy for
  MAD-managed result storage. All producers and readers of managed results use
  it; there are no per-row permission checks and no recursion over arbitrary
  directories. Cache-root and namespace naming/hash identity are unchanged.
- **POSIX/Apple contract.** Managed namespace directories are real,
  current-user-owned directories at mode `0700`; managed files are real,
  current-user-owned regular files at mode `0600` (more restrictive owner bits
  are preserved, never widened). Creation uses owner-only creation primitives
  (umask-independent `openat`/`mkdir` paths and private sibling temporaries),
  not a public-mode write followed by chmod. On Apple, extended ACLs are
  inspected: explicit/inherited ALLOW entries for other principals are removed
  (or cause refusal when an unknown entry cannot be interpreted), while DENY
  and owner ALLOW entries are preserved. `chmod 700` alone is not treated as
  proof of privacy when a foreign ACL exists. On iOS managed atomic writes
  retain `NSFileProtectionCompleteUnlessOpen`; app-group `Cache` leaves remain
  reachable by sandboxed apps in the same group (same POSIX user). Linux
  effective access follows POSIX mode/ACL mask rules; no Linux extended-ACL
  inspection is claimed beyond mode/owner validation. Existing restrictive
  modes are never widened.
- **Windows contract.** Managed directories receive a protected DACL granting
  only the current user, `SYSTEM` and `Administrators`, and files receive the
  equivalent file DACL; inherited broader grants are not accepted as privacy
  for a directory. Existing objects are inspected with
  `GetSecurityInfo`/`GetAce`, ownership is checked against the current token,
  deny entries are preserved, unknown ACE types fail closed, and a NULL DACL is
  replaced with the owner-private defaults. Fresh/atomic files are created
  with the private security descriptor before sensitive bytes are written.
  The volume must be local and report persistent ACLs; UNC/device paths,
  mapped/remote drives and non-ACL filesystems are refused. Repair of an
  existing permissive directory applies the protected DACL through the open
  handle without a tree-wide inheritance rewrite, so unrelated direct
  children keep their stored ACLs (matching POSIX leaf repair) while newly
  created children inherit the protected DACL normally; recognized managed
  artifacts are tightened one level individually. `SYSTEM` and privileged
  administrators are platform-trusted owners and are not isolated by this
  contract. Paths beyond the engine's legacy Windows `MAX_PATH` limits are not
  specifically supported or tested. Windows ACL behavior was compiled and
  exercised through the native engine suite on the workstation; ordinary
  non-elevated execution and a second interactive Windows account are not
  available in that environment and are recorded as coverage limits in the
  private review.
- **Ownership and path safety.** Exact home, temporary, general
  Caches/Application Support/Documents roots, system/library/volume roots and
  Windows profile/temp/drive roots are protected containers and refused as
  managed leaves without modification. Managed result directories must lie
  below a supported per-user cache, temporary or Apple app-group root;
  arbitrary document/export/system paths are refused untouched. Paths inside
  a supported root are acted on only at their own leaf. Existing non-private
  directories are only tightened when their leaf has a recognizable
  MAD-managed namespace name (numeric hash/handle, `Cache`, `mac-designer`,
  a `mad-*` workspace, or a UUID temporary workspace); an arbitrary existing
  directory is refused unchanged.
  Symlinks/reparse points, unexpected file/directory types and ownership
  mismatches are refused with structured errors without following or
  modifying a target. Unsupported/network/shared locations refuse publication
  and managed-result consumption instead of silently relocating storage.
  Report definitions remain shareable and document-only operations remain
  usable.
- **Existing cache treatment.** Only a demonstrably MAD-managed, current-user
  leaf namespace can be tightened in place, and tightening removes group/other
  access only. When a directory was not already private, recognized direct MAD
  artifacts (and the `mac-designer` cache subdirectory, one level) are also
  tightened; unrelated files/directories and unexpected non-regular/shape-only
  entries are preserved untouched. There is no recursive migration,
  chown/chmod of arbitrary directories, deletion, rewrite or implicit refresh;
  a healthy previous generation is preserved on a failed refresh. Existing
  result bytes and publication identity are unchanged by a read-only repair.
- **Coverage.** Managed artifacts include cache namespaces, row `.maddb`
  databases (pre-created privately before SQLite opens them, so SQLite never
  creates the main database permissively; sidecars inherit the private parent),
  retained/stable maps, receipts, publication-format markers, parameter keys,
  telemetry sidecars, publication locks, pins/stage markers, composer scratch,
  operation layout `.madac` scratch and session/preview/workspace directories
  (including their `rows.sqlite3`). Explicit export destinations, document
  archives/guts/thumbnails, definitions/recovery/credential stores and unrelated
  application caches are intentionally unchanged; the private evidence
  inventory records each path and disposal.
- **Failure behavior.** `MADPrivateStorage` returns `NO` with
  `MADPrivateStorageErrorDomain` (and works with `error:NULL`); owning
  surfaces preserve their established domains where callers depend on them
  (publication lock `E_GENERATION`, receipt/loader `E_GENERATION`, layout and
  SQLite initialization errors with the privacy error as underlying). The CLI,
  `serve` and native loaders report actionable privacy refusal instead of
  returning rows, expose no result content or parameter values in diagnostics,
  and keep the definition usable for document-only operations.
- **Lock/pin lifetime and read-only consumption.** Cached reads continue to use
  the existing short publication lock and durable generation pins (the pin
  markers are created owner-private and released on close); the managed cache
  namespace therefore remains owner-writable. Read-only/offline consumption
  makes no source connection and does not rewrite existing result files,
  receipt or maps, as verified by byte/mtime/identity checks; a filesystem
  namespace made non-writable is refused by the existing lock/pin contract
  rather than silently bypassing publication coordination.
- **Verification and performance.** Permanent Apple/Linux/Windows unit and
  integration coverage is in `MAD/MADTests/MADPublicationIntegrityTests.m`,
  `Linux/Tests/MADPublicationIntegrityTests.m` and
  `Windows/Engine/Tests/MADPublicationIntegrityTests.m`, plus the compiled-CLI
  process suite `CLI/Tests/run-private-storage-tests.py`. Exact test commands,
  results, platform limits, before/after permission evidence and the focused
  large-ledger performance comparison are retained in the private BUG-083
  engineering review and sanitized PR artifacts; this document does not claim
  unmerged verification as merged status.

### BUG-083 correction — independent review reconciliation

The independent Engineering Director review of `54537b0f6`/`20e9e1c03`
identified six implementation concerns. The correction on the same branch
(`fix/bug083-private-result-storage`, code/tests commit `daf936e4b`) and the
final targeted reconciliation after review of `ff3370b0e` (code/tests commit
`261b3829d`, pending independent re-review) refine the filesystem contract
above without changing its scope, format or ownership direction:

- **Active SQLite database lifetime and advisory locks.** On POSIX/Apple,
  SQLite advisory locks are process-associated and can be silently released by
  closing any independent descriptor for the database file (or, in WAL mode,
  its `-shm` sidecar). An in-process active-database registry
  (`+registerActiveDatabaseAtURL:` / `+unregisterActiveDatabaseAtURL:`) now
  coordinates every storage helper: validation of an active file is
  metadata-only and never opens it; permission repair of an active file or
  active sidecar is refused with `MADPrivateStorageErrorDatabaseInUse`;
  plain-file copy and atomic write refuse active destinations/sources; SQLite
  online backup (`MADDatabaseSqlite3 +copyDatabaseAtURL:toURL:durable:error:`)
  is the supported database copy path. The registration follows the actual
  SQLite connection lifetime: open registers before `sqlite3_open_v2` and
  transfers the active token to a private connection-attached function whose
  `xDestroy` callback unregisters only when SQLite actually destroys the
  handle (including after deferred `sqlite3_close_v2`). `sqlite3_close()` is
  attempted first so `SQLITE_BUSY` is handled explicitly; outstanding
  statements, BLOB handles or backups keep both locks and registration until
  the external owner releases them. Only statements owned by
  `MADDatabaseSqlite3` are finalized; unrelated statements are never finalized.
  A failed close retains the handle for retry instead of overwriting or losing
  ownership, and the direct own-connection checkpoint/copy paths fully
  finalize their private handles before releasing registration. This avoids
  silently invalidating another active `MADDatabaseSqlite3` connection's
  transaction locks and does not add global serialization or change
  journal/locking semantics. SQLite-created sidecars (`-journal`, `-wal`,
  `-shm`) may carry ambient `0644` modes while the connection is active; the
  owner-private `0700` namespace directory protects effective access, active
  repair is refused rather than tightening a sidecar independently, and a
  closed namespace can be repaired later. D2 content-hash verification must
  retain this constraint: it must not open and close an active SQLite database
  (or sidecar) independently; it must use an active registered
  connection/snapshot or wait for legitimate close. Permanent regressions cover
  DELETE/TRUNCATE/PERSIST/WAL write transactions and DELETE/WAL read
  transactions through actual production helpers, a SQLite online backup, and
  a competing process which must remain blocked until the holder
  commits/rolls back and closes or until an externally owned stepped statement
  is finalized (Linux fork regression, Windows real spawned-process
  regression including outstanding-statement protection, Apple in-process
  regression plus a native macOS `/usr/bin/sqlite3` competing-process
  regression; the iOS simulator process model does not provide `fork`, and
  host macOS probe evidence is retained in the private review). Additional
  lifetime regressions cover failed initialization cleanup, ordinary and
  repeated closure, multiple simultaneous connections, wrapper-dealloc bulk
  statement cleanup and subsequent legitimate private-storage operations.
- **Failed reopen/transition state.** `MADDataTableFast` detaches previous
  connections before transition, records the first reopen/load failure in
  `storageError` even when `error:NULL`, leaves both connection slots nil, and
  refuses subsequent reads/writes/reset/bulk operations; it never reads,
  drops, vacuums or inserts through a previous database under a new identity.
  The four convenience enumerators
  (`enumeratorForAllObjectsSortedRowIdOnly`, `enumeratorForKeyObjectsSorted`,
  `enumeratorForAllObjectsSorted`, `enumeratorForRowIds:`) and ordinary/slice
  enumeration check `storageError` before constructing any connection from a
  possibly stale `urlFastCache`; a failed table returns an error-carrying empty
  enumerator (or nil plus the copied error for the explicit error-pointer
  slice contract) and never reopens or mutates the prior database, including
  when a map/plist load fails before replacing the previous URL. Successful
  explicit recovery clears the failure and enumerates only the new location.
  `MADArrayCaching` records legacy and layout reopen/prepare/open failures as
  first-class `bulkInsertError` state, resets legacy/layout runtime state to
  `Unknown` on failure, finalizes partially prepared statements, and rejects
  reads/counts rather than returning stale rows, stale decoded pages or a
  successful reset/refresh. Successful reopen/load/initialization clears the
  recorded error; existing zero-row, read-only, historical and layout
  contracts are preserved.
- **Managed ownership and repair boundaries.** Validation-only operations
  (`+validateManagedFileAtURL:error:`, diagnostics) accept an existing
  owner-private file without modifying it. Permission mutation/automatic
  repair of an existing non-private file or directory requires both a
  validated supported-root path and recognized managed namespace/artifact
  provenance, plus current-user ownership, no intermediate/final symlink or
  reparse point, no mount crossing and no unexpected hard link
  (`MADPrivateStorageErrorUnexpectedHardLink`). Caller-provided temporary
  directories keep their established creation contract; historical absolute
  row URLs are accepted only for the current cache directory, validated
  read-only and never tightened (including `MADDataTableFast` load). A
  `MADURLFactory` URL returned after namespace preparation logged a failure is
  not trusted by `MADDataTableFast`, `MADArrayCaching` or the
  `MADFileUtilities` cache-removal helpers: managed Caches and app-group
  directories are verified/re-prepared before opening SQLite files, removal
  refuses an unsafe namespace without traversal/deletion, and nil URLs fail
  cleanly. Replacing an existing non-private file through the private write or
  copy helpers follows the same provenance gate; creating a new file in a
  validated caller directory or rewriting an already-private caller file
  preserves the legitimate storage contract. Unrelated files/directories,
  intermediate symlinks, hard-linked targets, protected containers and foreign
  ownership remain unchanged.
- **Parameter identity key policy (owner decision).** An existing
  `.publication-param.key` with group/other access is treated as untrusted and
  is never automatically tightened then implicitly trusted. Receipt validation
  checks the existing key read-only before any generic directory repair; the
  key is excluded from automatic repair artifact names; verified consumption
  dependent on an untrusted key is refused with a structured actionable error;
  existing key bytes, data and publication identity are preserved; and
  deliberate owner recovery (restoring owner-only protection on the same key
  bytes) remains compatible with publication identity. No key regeneration or
  rotation occurs during reads, and no future execution-context HMAC/credential
  work is implied here.
- **Partial repair sequencing.** Child repair completes (or fails) before the
  parent directory is tightened, on both POSIX and Windows; the first error is
  preserved and traversal stops on failure. A failed partial repair therefore
  leaves the parent non-private so a later retry rescans the incomplete child
  instead of taking the already-private shortcut; nested managed directories
  (`mac-designer`) and unrelated children are preserved. Windows now stops on
  the first nested failure instead of overwriting it with a later success.
  Routine reads do not enumerate directories unconditionally; repair scans are
  bounded to recognized managed children one level when repair is requested.
- **Verification additions.** Permanent regression coverage for the above is
  in `MAD/MADTests/MADPublicationIntegrityTests.m`,
  `Linux/Tests/MADPublicationIntegrityTests.m`,
  `Windows/Engine/Tests/MADPublicationIntegrityTests.m`,
  `MADSqlite3/MADSqlite3Tests/MADDatabaseSqlite3DatabaseTests.m` and the
  corresponding Linux/Windows ported database suites, plus the compiled-CLI
  private-storage process suite. Public error codes appended for the
  correction are `MADPrivateStorageErrorNotFound` (9),
  `MADPrivateStorageErrorDatabaseInUse` (10) and
  `MADPrivateStorageErrorUnexpectedHardLink` (11); existing codes/domains are
  preserved. Raw failing-before probes, multi-process locking experiments,
  platform verification and performance evidence are retained in the private
  BUG-083 engineering review.

### R1.0D2A receipt v3 read contract, canonical serialization, identity model and semantic validation (2026-12-27, branch `feat/r10d2a-receipt-v3-metadata`, in review)

The Engineering Director-approved R1.0D2A assignment implements the first
production-code portion of R1.0D2. It is metadata infrastructure only: it
parses, represents, validates and canonically serializes the approved receipt
v3 revision-3 metadata contract while leaving v1/v2 production behavior,
writing, content verification, verified-result ownership and consumption
unchanged. Implementation commit: `20d42fafe762ad9cbfc5b08824bb5015861f453d`;
independent-review correction commit: `0e2c8a7bd07ef0334112107d2e687c63bcd4b599`
(branch based on master `282a9b55e` after PR #145 merged BUG-083).

- **Components and ownership.** `MAD/Source/MADReceiptV3JSON.{h,m}` owns strict
  UTF-8/JSON parsing, canonical serialization, receipt-file framing and
  primitive identity/timestamp/type-table helpers (no Foundation JSON
  serialization; documented 256-level nesting bound and linear scans).
  `MAD/Source/MADReceiptV3.{h,m}` owns immutable receipt, result-entry,
  column, integrity, source, parameter/fingerprint, execution-context,
  execution, map-marker, observation, expectations and validation-result
  objects, the error/state vocabulary, pure `metadataSha256` digest helper and
  map-marker dictionary parsing. `MAD/Source/MADReceiptV3Validation.m` owns
  parsing and internal/contextual semantic validation. `MADReceiptV3Internal.h`
  is framework-private. Public headers are `MADReceiptV3.h` and
  `MADReceiptV3JSON.h` (added to the MAD umbrella); no new framework, driver,
  dependency, public CLI or document format was added.
- **Validation contract implemented.** Strict UTF-8 without BOM; duplicate
  object-key rejection before dictionary conversion including
  escaped-equivalent spellings; string escape/control/surrogate rules; exact
  canonical integer tokens in `[-(2^53-1), 2^53-1]` with boolean/numeric
  distinction and rejection of fraction/exponent/negative-zero/booleans/nulls;
  envelope/unsupported checks before schema (version, rowStorage,
  integrityAlgorithm, capabilities, column types, future
  schemes/scopes/algorithms); exact required/optional/unknown field sets;
  `metadataSha256` over `MAD-RECEIPT-METADATA-V3\n` plus canonical payload with
  no trailing newline; canonical complete-file serialization with exactly one
  LF; strict UTC calendar timestamps and `executedAt <= publishedAt`;
  publication/execution/generation/name associations; unique IDs/files; node
  key/queryIdentifier relationships; capability ordering/baseline; column
  keys/type/deterministic encoding and Decimal/Number-only positive scale
  1–38; internal source-keyId coherence with `executionContext.keyId`; and
  contextual comparisons against supplied expectations for parameter
  presence/binding, execution definition, execution-context keyId/binding,
  declared opaque source identities, node plan completeness, retained-map
  marker fields and supplied observed map digest/length, optional auxiliary
  stable-map marker (current agreement or stale warning) and optional
  presentation-only document-revision warning. Parsed JSON objects retain
  ordered exact key/value pairs indexed by an exact UTF-16 code-unit hash
  index rather than Foundation string/dictionary equality, preserving
  canonically distinct keys (for example composed and decomposed spellings)
  on GNUstep Windows where runtime `NSString` equality can normalize;
  column-key and capability uniqueness checks use the same exact key index.
- **Clarified decisions recorded (implementation-level, not broader design
  closure).** An internally contradictory `sources[].identity.keyId` versus
  the receipt's own `executionContext.keyId` is `inconsistent_metadata` before
  any external context comparison; an internally coherent receipt whose
  required context differs from supplied current context is
  `context_incompatible`. Unknown logical type tokens are
  `unsupported_publication`; scale is accepted only for Decimal/Number at
  1–38, and `dataPercision` is never reinterpreted as general precision;
  precision/nullability/temporal semantics remain DESIGN-008/3E.3C pending.
  Missing required expectation evidence produces the distinct
  `verification_evidence_unavailable` outcome (no failure category, never a
  metadata-validated claim); `checkedFacts` reports completed checks that
  satisfied their applicable policy, so failed, unavailable or incomplete
  comparisons never establish a fact, collection-level facts require the whole
  collection check, and previously completed successful facts remain visible
  on failed/evidence-unavailable results. Warning-bearing
  `AuxiliaryStableMap` and `DocumentRevision` bits do not imply exact identity
  equality; inspect the corresponding warnings. Diagnostics preserve known
  schema members and safe positional indices, using `<unexpected>` for unknown
  member names and unvalidated dynamic node identifiers; receipt values are
  never echoed.
- **Compatibility and non-claims.** Existing writers still emit v1/v2 and no
  v3 publication/consumption is enabled. Permanent tests confirm the existing
  v1/v2 reader refuses a v3 `generation.json` with `MADPublicationReceiptStateInvalid`
  and `E_GENERATION` (`com.everydayapps.mad.madql`), never legacy fallback.
  The component opens no row database/map, hashes no file bytes, parses no
  claimed map bytes from disk, owns no SQLite connection and implements no
  verified-result handle, connection factory, commit writer, consumer state or
  delivery behavior. The integrity objective remains accidental-corruption
  detection only (not authenticity, adversarial tamper resistance or
  power-loss durability). `BUG-073`, `BUG-079` and `BUG-080` remain open;
  `BUG-084` remains Investigate; `DESIGN-008`/`014`/`015`/`016`/`017` remain
  pending for their broader decisions.
- **Conformance usage.** Production native suites consume the committed D1.5
  fixtures directly (never regenerating expected values): all 4 complete
  examples with exact canonical payload/checksum-input/canonical-file bytes,
  lengths, SHA-256 and `metadataSha256`; all 55 receipt cases; all 40
  canonicalization vectors and 4 framing vectors; plus receipt-level lexical/
  numeric/unsupported mutations, recomputed-digest semantic mutations,
  context/source classification, evidence availability and checked-facts
  honesty, marker parsing/observation contracts, mutable-input isolation,
  repeated/concurrent independent operations, diagnostics privacy and the
  legacy v1/v2 refusal guard. Reference-only optional `jsonschema` checks are
  not production dependencies; future integration expectations for same-count
  row substitution, retained-map byte substitution and coherent rewrite are
  deferred to D2B/D3/D4. The production/coverage matrix is in
  `scripts/conformance/README.md`.
- **Independent-review correction (2026-12-27, commit `0e2c8a7bd`).**
  The Engineering Director's review approved the architecture subject to two
  targeted corrections. Diagnostic construction now replaces unknown JSON
  member names and unvalidated dynamic node identifiers in field paths with
  the safe placeholder `<unexpected>`, while keeping precise known-schema
  paths and validated positional paths and never echoing values. `checkedFacts`
  bits are set only after their complete comparison satisfies policy; failed,
  unavailable or incomplete checks—including later collection members—do not
  establish a fact, while previously completed facts remain on failures; the
  warning-bearing auxiliary-map and document-revision bits are documented as
  policy-completed comparisons rather than exact-equality proof. New permanent
  sentinel-privacy and exact checked-facts regression suites reproduced 48
  failing checks on reviewed HEAD `ead2bf5` and pass after the correction
  (Apple/Linux/Windows 16 tests; Linux/Windows 4,042 checks). Prior benchmark
  evidence remains historical from the pre-correction implementation; no new
  performance campaign was run for this narrowly scoped correction.
- **Verification on corrected branch (implementation `20d42fafe`, correction `0e2c8a7bd`).** Linux
  GNUstep `MADReceiptV3Tests`: 16 tests / 4,042 checks / 0 failed; full Linux
  image/ctest gate 137/137 suites pass; Apple iOS Simulator focused suite: 16
  tests / 0 failures; focused Apple ASan+UBSan: 16 tests / 0 failures / no
  sanitizer findings; Apple existing `MADPublicationIntegrityTests`: 14 tests
  / 0 failures; Linux ASan+UBSan targeted run: 16 tests / 4,042 checks / 0
  failed, exit 0, no sanitizer findings (leak detection disabled for the
  GNUstep harness); native Windows build: 137 executables built, 0 failures,
  and `MADReceiptV3Tests`: 16 tests / 4,042 checks / 0 failed,
  `MADPublicationIntegrityTests`: 18 tests / 587 checks / 0 failed, smoke: 0
  failures; Tier 0 docs/links/registers/localization/source-list/version/
  skills checks pass. Prior TSan run remained clean before the targeted
  correction (correction did not change concurrency paths); optional benchmark
  evidence for ordinary and large composed synthetic receipts remains
  historical pre-correction evidence (Linux GNUstep Debug, Apple Simulator and
  native Windows opt-in runs) retained privately and is not represented as a
  corrected-implementation measurement; no performance budget is waived or
  invented. UI coverage disposition: intentionally internal metadata
  infrastructure; no user-facing capability, workflow, save/reopen contract or
  platform parity claim changed (reviewed unchanged).

### R1.0D2B verified-result ownership, content verification and SQLite lifetime integration (2026-12-28, branch `feat/r10d2b-verified-result-ownership`, implementation commit `8cbe0f9f1`, merged in PR #148 at `301be271e`)

The Engineering Director-approved R1.0D2B assignment implements the internal
engine portion of receipt v3 verified-result ownership and content verification.
Base revision: `8a3ae910373ceb7d4bb0864bc1581a12db323881` (PR #146 merged
R1.0D2A; PR #147 merged BUG-086 at `154235ac0`). Scope is intentionally
internal: existing writers still emit v1/v2, existing ordinary readers still
refuse v3 generation receipts, and no CLI, `serve`, layout, native UI or
delivery contract is activated (that remains D3 onward).

- **Components and ownership.** `MAD/Source/MADVerifiedResult.{h,m}` owns the
  engine-internal `MADVerifiedResult` handle, immutable supplied evidence and
  options, per-entry state and the `MADVerifiedRowSource`/`MADVerifiedRowLease`
  contract implemented in `MADSqlite3/Source/MADVerifiedRowAccess.h`.
  `MADDataTableFast` loads only verified retained-map bytes, retains the
  per-entry verified state, and routes verified connections and every
  enumerator (`objectEnumeratorFromRow:limit:`, keyed/row-id sorted
  enumerators, row-id enumeration) plus slices and reads through the handle's
  lease factory; `MADDataTableObjectEnumerator` and
  `MADDataTableSingleColumnEnumerator` hold/revalidate/cancel leases and close
  dependent resources before release. `MADReportExportSource` exposes an
  internal verified export source so row readers use the same lease path.
  `MADPrivateStorage` adds checked active-database registration and
  verified-reader claims (multiple verified readers allowed; a path-based
  SQLite open is refused while a claim is held, and verified acquisition is
  refused while an active SQLite connection or deferred-close handle remains),
  preserving BUG-083 POSIX/Windows lock lifetime. `MADDatabaseSqlite3` opens
  verified connections only through the bound descriptor/snapshot filename with
  `SQLITE_OPEN_READONLY|SQLITE_OPEN_FULLMUTEX|SQLITE_OPEN_URI` and does not
  register pathname-based active SQLite state for those connections; deferred
  close keeps the lease alive until SQLite actually destroys the connection.
- **Verification contract implemented.** Opening a handle validates the private
  cache directory, acquires the shared publication lock with cancellation/
  timeout, reads `generation.json` through a private descriptor (bounded size),
  parses the strict D2A receipt, validates expected publication/generation and
  selected identifiers, pins every entry under the lock, releases the lock
  before expensive I/O, verifies the exact retained-map bytes through a
  non-symlink descriptor (streaming `MADStreamingSHA256`, checked length,
  identity before/after and test interlocks) and parses the map only from that
  verified byte buffer. Map validation checks marker schema/publication/
  generation/query identifier/version, physical column keys and order counts,
  column identifiers/type tokens/encodings/scales and effective column/schema
  agreement against receipt metadata, row counter and `urlFastCache` shape, and
  rejects missing/extra/sidecar files, links, non-private files, truncation,
  digest/length mismatch, malformed/unsupported maps and malformed markers.
  D2A contextual validation receives observations built from these actual
  bytes (marker state, observed digest/length) rather than receipt
  self-claims; unavailable evidence is reported as
  `verification_evidence_unavailable`, never as metadata-validated success.
  Row content is verified with the same streaming SHA-256 and exact length
  over the chosen verified descriptor/snapshot (never by trusting a pathname
  check); a handle exposes per-entry verification state and never substitutes
  a later generation. Real map and row bytes are exercised for both adapters
  by permanent tests through the internal path; no public v3 bypass exists.
- **Adapters and fallback.** Automatic mode uses a verified descriptor path
  only where the linked platform SQLite preserves the descriptor path through
  `xFullPathname` and `xOpen`: Apple `/dev/fd/N`, where new connections were
  observed opening the retained descriptor object (read-only/immutable/no-sidecar
  rules). On Linux, the linked SQLite 3.53.3 unix VFS resolves both
  `/dev/fd/N` and `/proc/self/fd/N` to the referenced ordinary pathname in
  `xFullPathname` before `xOpen`; a forwarding-VFS test proved that after a
  rename replacement, a new raw SQLite connection and a new MAD verified
  connection/enumerator read replacement B (1350) even though the retained
  owner descriptor, duplicate and restored pathname matched A. The Linux
  descriptor adapter therefore fails closed: explicit
  `MADVerifiedResultAdapterDescriptorPath` refuses with `adapter_unavailable`
  (`descriptor_path_unavailable`), and automatic mode uses the verified private
  snapshot. When descriptor binding is unavailable (native Linux and Windows)
  or explicit `MADVerifiedResultAdapterPrivateSnapshot` is requested,
  verification copies and hashes the row database in one bounded streaming pass
  into owner-private `0700`/`0600` storage created through `MADPrivateStorage`,
  reopens and verifies the finalized snapshot length/SHA-256/identity against
  the receipt, and opens SQLite read-only/immutable against that snapshot; the
  snapshot directory/files are deleted on close/invalidation failure paths.
  Apple snapshot connections use `/dev/fd/N`; Linux opens the owner-private
  snapshot pathname after storage/identity validation, and Windows holds a
  read-only `FILE_SHARE_READ` handle that denies modification/replacement.
  Snapshot-object substitution before admission is refused before SQLite
  (`content_digest_mismatch`/`snapshot_path_changed`) with zero B exposure;
  same-user malicious tampering with the private snapshot after admission is
  outside the accidental model, as recorded in the design's residual limits.
  The Linux automatic fallback adds copy time, a finalized-snapshot whole-file
  hash (2× row bytes at first access), temporary disk space and small reuse
  overhead versus the former descriptor path; this bounded implementation
  choice and cost change are recorded for owner review against `DESIGN-014`/
  design §11; no default-policy or budget preference is declared approved here.
- **Operation boundaries and lifetime.** Descriptor identity (`dev`/inode/size/
  mtime POSIX; volume/file index/size/write/change Windows) is checked before
  each lease/exposure and on every read/enumerator revalidation; pathname sidecar
  and private-snapshot privacy/path-name checks run at opening, fresh
  verification and new-connection acquisition rather than per row. Full
  enumeration, row-id enumeration and fresh operations rehash row bytes;
  limited/slice operations and reuse within the verified epoch perform identity
  checks without rehashing (measured zero bytes hashed on reuse). Any mismatch,
  cancellation, invalidation or close cancels dependent enumerators/connections,
  removes snapshot/staging files, refuses new acquisitions and releases pins
  only after dependent resources close; a close timeout fails without
  releasing pins. Test-only interlocks are inert in production and cannot grant
  verification. Residual limit disclosed: same-inode in-place modification after
  the last verification boundary that preserves size/mtime (or during an
  already-open descriptor read before the next operation boundary) is not
  precluded by pathname identity checks and is detected at the next fresh
  verification boundary; the snapshot isolates subsequent reads from original
  cache modifications. Pins remain protective against prune, not mutation.
- **Compatibility and non-claims.** Existing v1/v2 writers and readers are
  unchanged; accidental-rewrite detection is not authenticity, adversarial
  tamper resistance or power-loss durability. A v3/unversioned/v1/v2 receipt
  cannot fall back to legacy or latest generation through the verified path;
  v1/v2/unversioned receipts classify as unverified historical evidence rather
  than verified v3. `BUG-073`, `BUG-079` and `BUG-080` remain open because
  delivered CLI/serve/native surfaces do not yet consume this internal handle
  and derived-layout identity is still pending; `BUG-084`, `DESIGN-008`/`014`/
  `015`/`016`/`017` and D3–D6 remain pending/deferred. Metadata-only receipts
  and existing metadata-only surfaces retain their existing semantics; this
  component adds no public CLI/document format or user-facing capability.
- **Permanent tests and verification.** `MAD/MADTests/MADVerifiedResultTestBody.h`
  is shared by Apple XCTest and Linux/Windows headless wrappers (11 tests:
  327 checks on Linux, 311 on Windows because descriptor-specific checks are
  unavailable there; Apple 11 tests). Coverage includes SHA-256 vector, exact
  decimal/NULL/zero-row/composed fixtures, paired adapters, deterministic
  replacement after digest before first SQLite open, replacement between open
  and second enumerator and between map hash and parse, same-file in-place
  mutation and fresh-operation refusal, same-size/count corruption, missing/
  truncated/malformed maps, sidecars, links, permissions, wrong marker/
  schema/version, unavailable evidence and warning/checked-facts honesty,
  per-entry composed ownership, concurrent readers, competing publication and
  prune, unverified opener refusal, explicit invalidation, early termination,
  cancellation during hashing/acquisition/enumeration, export-staging/sentinel
  preservation, descriptor leaks (POSIX fd count), live stepped-statement
  BUG-083 lock holding, competing-process lock with fork/POSIX helper and final
  release. Existing required BUG-086 tests
  (`testPrivateStorageConcurrentWritesAndCopiesKeepOpenDescriptors`,
  `testConcurrentOfflineExportsAndPageReadsShareOneCoherentPublication`) and
  existing regression suites pass on Linux/Apple/Windows as recorded in the
  PR and private R1.0D2B review. Linux ASan+UBSan targeted run passes 11 tests/
  327 checks with no findings (leak detection disabled for GNUstep). macOS
  iOS Simulator focused run passes 11 tests and regression suites; native
  Windows build succeeds (138 executables, 0 failures) and all selected suites
  pass (including 65 exporter tests, 1368 checks); the full Linux source-build
  gate and final exact-revision results are recorded in the PR evidence and
  private engineering review. The opt-in benchmark remains disabled in normal
  test runs.
- **Representative paired performance (Linux Release, GNUstep arm64 container on
  Apple M4 16 GB host; warm cache; three iterations except metadata parse 50
  iterations; `MAD_VR_BENCHMARK=1`, 331,603-row ledger fixture and 500,000-row
  synthetic fixture, composed 20,000-row/two-entry fixture).** Values are
  medians from the retained opt-in benchmark log; first verified access includes
  handle open, receipt/map/row verification, first table and first row read
  (measurement follow-up commit `e1df3b967`):
  ledger331k (20,430,848 B row; 20,431,931 B hashed first access including
  1,083 B map): descriptor first verified access 11.15 ms / 0 copied, snapshot
  16.77 ms / 20,430,848 B copied; reuse 0.06 ms / 0.20 ms (0 B hashed); fresh
  operation 6.68 ms / 6.91 ms (20,430,848 B hashed); full 331,603-row
  enumeration 2,275 ms / 2,351 ms (20,430,848 B hashed once, no per-row hash).
  synthetic_large 500,000 rows (20,267,008 B row): descriptor first access
  11.72 ms / snapshot 14.37 ms (+20,267,008 B copied); reuse 0.06 / 0.20 ms;
  fresh 7.5-7.7 ms (20,267,008 B hashed); full 500,000-row enumeration
  1,837 ms / 1,829 ms (20,267,008 B hashed once); metadata parse 0.24-0.34 ms
  and zero hashed/copied for all fixtures. composed20k (two entries, 1,589,248 B
  row bytes total): composed open+first access 4.37 ms descriptor / 5.66 ms
  snapshot (1,590,977 B hashed including maps; snapshot copied 1,589,248 B);
  reuse 0.10 / 0.32 ms; fresh both entries 0.70 / 0.95 ms (1,589,248 B hashed).
  Process max RSS rose from about 49 MB baseline to 72-77 MB for the 20.4 MB
  ledger fixture and up to 115-120 MB after the 500,000-row synthetic fixture;
  snapshot temporary disk cost equals one verified row file per handle (about
  20.4 MB for the 20.4 MB fixture), removed on close. An intermediate
  implementation validated snapshot privacy/path and descriptor sidecars on
  every row revalidation, making a 500,000-row snapshot enumeration take about
  60.6 s; moving those checks to connection/open/fresh boundaries and keeping
  the per-table lock conditional for verified tables restored parity at about
  2 s. These are representative measurements, not production budgets; no
  universal threshold is set. Full private evidence is retained under
  `/Users/michael/Projects/Reports-Evidence/mad-r1.0d2b/`.

### R1.0D2B independent-review correction (2026-12-28, branch `feat/r10d2b-verified-result-ownership`, correction commit `8b425f033`, merged in PR #148 at `301be271e`)

The Engineering Director's review of PR #148 returned HOLD with five required
corrections and three evidence repairs. Base remains
`8a3ae910373ceb7d4bb0864bc1581a12db323881`; the correction preserves the
internal-only scope (v1/v2 writers, ordinary readers, ordinary v3 refusal,
BUG-083/086 protections, no CLI/`serve`/UI/D3–D6 activation, no new
dependencies or custom VFS). Each correction is implemented and permanently
tested:

1. **Live-owner SQLite admission.** `MADDatabaseConnectionSqlite3` now owns a
   one-use `MADVerifiedConnectionBinding` shared by copies; every verified
   `MADDatabaseSqlite3` open atomically consumes it and asks the live lease
   owner to reserve an admission before SQLite sees a URI/filename. The owner
   validates the exact entry generation, adapter, URI, bound URL, retained map
   size/digest and live lease/handle state; stale, cancelled, closed,
   substituted, archived or descriptor-reused configurations fail before
   SQLite is touched. `MADVerifiedConnectionAdmission` supplies authoritative
   filename/URL, is revalidated before open and after open, and is attached to
   SQLite via a `sqlite3_create_function_v2` destructor token so the pending
   reservation/count remains until actual SQLite destruction (including
   `sqlite3_close_v2` with outstanding stepped statements). Opens now track
   individual reservation/open counts rather than one Boolean; failed opens
   roll back exactly once and the lease remains usable; multiple live
   connections on one lease are balanced individually. Verified table binding
   is owner-issued (`MADVerifiedTableBinding`): `MADDataTableFast` asks the
   live `MADVerifiedRowSource` to issue a binding for its exact map/generation/
   row URL instead of trusting caller-supplied map/source combinations.
2. **Lock-order inversion removed.** Documented core lock order is:
   `state.verificationLock -> handle._lock -> lease._leaseLock`; reader/table
   locks (`_verifiedLock`, `verifiedOperationLock`) are never held while
   acquiring `state.verificationLock` or `handle._lock`, and validation is
   prepared before taking the reader lock. Readers do perform short leaf state
   checks (`lease.isValid`/`failureError`, which take only `lease._leaseLock`)
   while holding their reader lock (`MADDataTableObjectEnumerator.m:403-412`,
   `MADVerifiedResult.m:1363-1367`); these are distinct from full lease
   revalidation, which runs outside the reader lock. Invalidation/cancellation
   handlers are queued in thread-local nested action scopes and run only after
   all verification/handle/lease locks in the call chain are released; state is
   published under synchronization before callbacks, and new reads are refused.
   Both `MADDataTableObjectEnumerator`
   and `MADDataTableSingleColumnEnumerator` revalidate outside the reader lock,
   detach SQLite resources under the lock, and finalize/close/release outside
   it; a post-barrier validity check refuses reads after published
   invalidation. Barrier tests force a stalled reader inside its lock against
   another thread detecting cancellation or same-size snapshot mismatch and
   require bounded completion, no deadlock and full teardown; simultaneous
   close callers and concurrent lazy snapshot creation/cleanup are also
   tested.
3. **Failure classification independent of optional error output.** Lazy map
   verification, snapshot copy/finalization, fresh verification and admission
   validations capture local failure causes unconditionally and classify
   cancellation versus content invalidation without consulting a caller error
   slot. Paired composed cases cancel during eager reload of a previously
   unselected map with a live sibling lease and compare `error:NULL` against a
   supplied error destination; both invalidate the whole handle, fail the
   sibling lease, release temporary budget and pins, and report cancellation
   identically; an actual corruption control marks content-invalid without
   cancelling the sibling.
4. **Finalized snapshot bytes proved.** Snapshot creation checks write and
   close/finalization errors exactly once (deterministic injected close
   failure test), reopens the finalized snapshot, verifies its length and
   streaming SHA-256 against the receipt, checks descriptor/path identity
   before and after, retains the verified descriptor for its lifetime and
   counts both the source copy hash and finalized snapshot hash in
   `totalRowBytesVerified`/`totalSnapshotBytesCopied`. SQLite binds to that
   verified object: Apple snapshot/descriptor connections use a verified
   `/dev/fd/N` descriptor URI; Linux snapshot connections open the
   owner-private snapshot pathname after storage and identity validation
   (snapshot-object substitution before SQLite is refused), because Linux
   linked SQLite resolves descriptor URIs to ordinary pathnames; Windows
   verified opens hold a read-only `FILE_SHARE_READ` handle (denying in-place
   write/delete) for the accepted snapshot. Admission uses cheap
   descriptor/path identity checks without per-connection whole-file rehash
   (which would regress connections/enumeration). On Apple each descriptor
   connection admission duplicates its own close-on-exec descriptor
   (`F_DUPFD_CLOEXEC`) for its authoritative `/dev/fd/N` URI, fixing a native
   macOS concurrency failure found under stress where concurrent `stat`/opens
   of the same `/dev/fd/N` node returned sporadic `EBADF`; descriptor integrity
   checks parse `/dev/fd/N` and `/proc/self/fd/N` and call `fstat` on the
   referenced descriptor rather than resolving a pathname. Same-size damage or
   substitution before acceptance and between configuration and first open
   with fresh verification disabled refuses with zero B exposure; snapshot
   substitution after acceptance before a new connection refuses as
   `content_digest_mismatch`/`snapshot_path_changed` before SQLite with zero B;
   changing only the original source path after a good snapshot still succeeds
   with exact verified A. The Linux fail-closed descriptor adapter and tested
   snapshot behavior are covered by `testVerifiedSQLiteOpenBindingAndSnapshotAdmission`.
5. **Map bounds before retention.** Per-map and aggregate retained-map limits
   use checked arithmetic and are reserved atomically under the handle lock
   before opening/allocating a map; concurrent lazy loads account against the
   same budget. Selected maps are retained; unselected map buffers are released
   promptly inside per-entry autorelease pools and budget diagnostics
   (`retainedMapBytes`, `peakRetainedMapBytes`) expose bounded peak retention.
   Reduced-limit tests cover exact boundary success, per-map and aggregate
   overflow refusal before map hashing/allocation, transient unselected
   release, exact transient-cap boundary, concurrent lazy success and contended
   overflow refusal, plus cleanup reset and descriptor/snapshot-dir leak
   checks. Production defaults remain 64 MiB per map and 256 MiB aggregate.

**Windows toolchain constraint found during correction verification.** The
native Windows build uses Clang 20.1.8 with the GNUstep 2.2 runtime (`-O0`).
Its outlined `@finally` funclets did not capture method `self` (direct
instance-variable access crashed; explicit `self` message sends became no-ops)
and did not propagate assignments to captured locals back to the function's
return value. The affected enumerator/table finally blocks now unlock through a
captured local lock pointer and a C helper; core verification cleanup runs in a
helper invoked with a captured handle; snapshot finalization (close, injected
close-failure check and error return) happens in the normal flow rather than
inside `@finally`. The Windows tree was rebuilt with the updated test body
(wrapper timestamp refreshed because the Windows build script treats
`MAD/MADTests` as outside its header timestamp scan) and all affected suites
pass at the final source commit.

**Evidence repairs.** Deterministic replacement tests now require the
interlock to have fired, independently prove the replacement by raw SQLite
reading B, capture OS denial where sharing protects a path, run a successful
unlocked replacement control, assert exact A cells/counts with zero partial B
output or only the specifically allowed descriptor refusal, and execute a
deliberately disabled-replacement negative control. The active-database lock
probe uses real physical column names, confirms the parent `BEGIN IMMEDIATE`
transaction and a live stepped UPDATE statement, forks before opening the
parent writer (avoiding inherited SQLite descriptors), synchronizes through
explicit pipes, attempts the conflicting child write only after the refused
verified acquisition while the parent lock is held, asserts `SQLITE_BUSY`,
releases the transaction, and asserts successful child acquisition afterward
with every result/setup outcome checked; it runs on Linux and native macOS.
Evidence independence is documented and tested: caller-supplied current facts
(definition digest, context key/binding, expected sources, node plan,
parameter declaration/fingerprint and optional presentation revision) are
supplied as literals independent of the fixture object/receipt and paired
with disagreement controls; metadata integrity and map association/content
facts come from the receipt and verified bytes. Deferred facts not verified by
this internal surface include opaque source identity/credentials, live
provider/schema data, execution-context authorization/trust, parameter value
semantics beyond the supplied fingerprint, auxiliary stable-map observation,
and exact document revision identity (presentation-only warning); no consumer
scope was added.

**Verification (tested source commit `8b425f033298728c0ca41c9cedf573e3673c5c42`; later documentation-only commits change no source).**

- **Linux full source-build gate:** `MAD_LINUX_IMAGE=mad-linux:r10d2b-gate ./Linux/build.sh` at clean tested commit (`dirty=false` in build identity) on Ubuntu 24.04.5 LTS, clang 18.1.3, image `sha256:fd1a0bf9ea2e...`, kernel 7.0.14-linuxkit aarch64: **138/138 ctest suites passed, 0 failed, exit 0** (9 inherited `NEED` items, 12 report items). `MADVerifiedResultTests` 16 tests/0 failed; focused run reports **16 tests, 683 checks, 0 failed**. `MADPublicationIntegrityTests` 19/0, `MADReceiptV3Tests` 16/0, `MADDataTableFastSelectTests` 43/0, `MADDataTableRegressionTests` 79/0 and `MADReportExporterTests` 78/0.
- **Focused Linux ASan+UBSan:** `mad-linux:asan` (`-fsanitize=address,undefined -fno-omit-frame-pointer`, `ASAN_OPTIONS=detect_leaks=0:abort_on_error=1`, `UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1`) ran `./MADVerifiedResultTests`: **16 tests, 683 checks, 0 failed, exit 0**, no sanitizer findings; leak detection disabled for the GNUstep harness.
- **Native macOS (lock probe):** macOS 26.7.4 (25G429), Apple M4, Xcode 27.2 (27B52), shared evidence DerivedData: `xcodebuild test` `MADTests/MADVerifiedResultTests` executed **16 tests, 0 failures** (`TEST SUCCEEDED`), including `testVerifiedActiveDatabaseCoordinationAndLockPreservation` over real SQLite locks, a checked parent `BEGIN IMMEDIATE` transaction with a live stepped UPDATE statement and a separate-process competitor.
- **Apple iOS Simulator (focused):** iPhone 17 Pro UDID `94952340-7629-4EBB-BBD3-6FEE068793B8`, runtime iOS 26.0, Xcode 27.2: focused suites `MADDataTableRegressionTests` 78, `MADPublicationIntegrityTests` 15, `MADReceiptV3Tests` 16, `MADReportExporterTests/testConcurrentOfflineExportsAndPageReadsShareOneCoherentPublication` 1 and `MADVerifiedResultTests` 16: **126 tests, 0 failures** (`TEST SUCCEEDED`).
- **Native Windows:** DESKTOP-9KV87CO, Windows 11 Enterprise Evaluation 10.0.26300, AMD64, clang/lld 20.1.8, GNUstep x64 Release, isolated tree `C:\dev\MAD-r10d2b`; SHA-256 of all 27 changed implementation/test/build files matched `8b425f033...` (0 mismatches). `Windows/Engine/build.ps1 -SkipToolchain -NoTest`: exit 0; affected suites all exit 0: `MADVerifiedResultTests` **16 tests/643 checks/0 failed** (fewer than POSIX because descriptor-only and POSIX fork/claim assertions are platform-conditional; Windows share denial assertions ran), `MADPublicationIntegrityTests` 19/604/0, `MADReceiptV3Tests` 16/4042/0, `MADDataTableFastSelectTests` 43/1453/0, `MADDataTableRegressionTests` 79/3570/0, `MADReportExporterTests` 65/1368/0, `smoke` 0 failures.
- **Paired Release measurements (same host/image):** `mad-linux:phase-b`, Apple M4 16 GB host, CMake Release `-O3 -DNDEBUG`, unchanged 331,603-row ledger + 500,000-row synthetic + composed 20,000-row fixtures; alternating baseline `d5b4d6163` and final `8b425f033` runs, medians of six samples per metric (metadata parse two samples). Descriptor first verified access: synthetic 11.273→11.236 ms, ledger 11.496→11.232 ms, same bytes hashed (20,267,874 / 20,431,931). Snapshot first verified access: synthetic 14.854→20.462 ms and ledger 14.149→20.562 ms, bytes hashed doubled (20,267,874→40,534,882; 20,431,931→40,862,779) with copied bytes unchanged (20,267,008 / 20,430,848), the required finalized-snapshot proof. Reuse descriptor: synthetic 0.061→0.084 ms, ledger 0.067→0.066 ms, 0 bytes hashed. Fresh verification: synthetic descriptor 6.799→6.812 ms, one row-file hash (20,267,008 bytes). Full enumeration: synthetic descriptor 1,812→1,807 ms and snapshot 1,790→1,799 ms; ledger descriptor 2,321→2,326 ms and snapshot 2,334→2,329 ms; each row file hashed once per fresh enumeration, no per-row hashing or pathname scans. Composed snapshot access hashed 1,590,977→3,180,225 bytes (copied 1,589,248) and took 6.008→6.144 ms.
- **Tier 0/documentation:** `check_links.py`, `check_registers.py`, `check_registers_test.py`, `check_site_facts.py`, localization `audit.py` (0 new findings), `sync_catalog.py --check`, `check_translations.py --require-complete`, `check_source_lists.py`, `versions.py check` and `check_mad_skills.py` all passed after the correction documentation update.
- **Evidence:** sanitized PR #148 artifacts updated at the final documentation-only PR head and identify tested source commit `8b425f033...`; complete raw correction logs and the private correction review are retained under `/Users/michael/Projects/Reports-Evidence/mad-r1.0d2b/correction/`. Remaining limitations: `DESIGN-014` automatic adapter/snapshot-cost acceptance remains with Michael; residual same-inode after-last-check mutation is unchanged; no D3–D6 surface is activated.

### R1.0D3A shared verified-result availability observation and consumption (2026-12-28, branch `feat/r10d3a-result-availability`, initial implementation/test commit `781f0d837`, PR #151 correction/tested source `74bbd9308`, base `6412be583`, merged in PR #151 at `bfae2a299`)

The R1.0D3A assignment implements the first internal shared consumer of the
merged D2B verified-result handle (PR #148 merged at `301be271e`): one engine
answer to what was checked for a requested operation/selection, whether the
result is structurally available and which count was observed, and whether this
operation may consume rows now. Base revision: `6412be58391583df46a49ad9a9d6ee8781c031f2`
(PR #150 merge; PR #148 merged D2B at `301be271e`). Scope remains intentionally
internal: existing writers still emit v1/v2, ordinary readers still refuse v3
generation receipts, and no CLI, `serve`, native app, save/restamp, export
delivery, layout identity, snapshot or public v3 activation is changed.

- **Components and contract.** `MAD/Source/MADVerifiedResult.h` extends the
  existing internal handle contract with immutable `MADVerifiedResultObservation`
  and `MADVerifiedResultEntryObservation`, operation kinds `InspectMetadata`,
  `InspectStructure` and `ConsumeRows`, structure/content state enums, a
  metadata-only open depth and `-observeOperation:queryIdentifiers:freshContent:error:`
  / `-validateObservation:error:`. No new serialization, persistent format,
  dependency or public API was added. `MADSqlite3/Source/MADDataTableFast.{h,m}`
  adds an internal `MADDataTableStructuralObservation` result from the existing
  verified map/table load path; it reuses the existing verified binding,
  ordinary-rowid table kind/ordered physical schema/types validation, header/
  size integrity and `SELECT COUNT(*)` recount rather than adding a parallel
  pathname reader or duplicate validator. Observations bind publicationId,
  metadataSha256, requested entries, job/operation kind, handle identity and a
  monotonic state epoch; `-validateObservation:error:` refuses a foreign, stale,
  closed or invalidated observation without changing immutable recorded facts.
- **Distinct facts and counts.** Metadata validation, structural observation,
  internal digest coverage and consumer readiness are separate: the handle's
  D2B `ContentVerified` digest state alone is never an all-clear. Per-entry
  `declaredRowCount` (receipt declaration) and `observedRowCount` (SQLite count
  after structural observation; `@0` for observed empty, nil for unknown) are
  distinct; metadata-only observation reports declared counts only and no
  availability/content claim. Successful structural observation requires the
  receipt, verified retained map and actual SQLite table to agree on count,
  ordinary rowid table kind, ordered physical columns and applicable declared
  types; it does not claim every cell value was validated. Inspection exposes no
  rows and closes its temporary table lease. Retained-map verification remains
  bounded; metadata-only open still verifies all retained maps and validates
  metadata against independently supplied evidence (missing evidence refuses
  `verification_evidence_unavailable`; definition/context disagreement preserve
  `definition_incompatible`/`context_incompatible`). Structural observation on
  a metadata-only handle reuses the existing adapter path, so where an entry was
  not already verified it pays the existing whole-file row hash (Apple
  descriptor) or verified private-snapshot copy plus source/finalized hashes
  (snapshot adapters), reported through exact observation work deltas/counters.
- **Baseline distinction reproduced.** On the reviewed base `6412be583`, a
  synthetic well-formed SQLite database with matching actual byte digest/length
  and internally consistent receipt/map declarations but a different physical
  count (declared 2, observed 3) or incompatible declared schema opened as
  `content_verified` with `rowContentVerified = YES` and
  `entry.rowCount = declared 2`; only later table loading refused
  (`MADDatabaseSqlite3` `RowCountMismatch` 4788 / `RowSchemaMismatch` 4789),
  leaving the handle still `content_verified` and the entry still
  `rowContentVerified = YES` (a conflicting stale success). A separate
  ordinary same-size byte-damage control was refused at open as
  `content_digest_mismatch`. After D3A the same matching-digest count/schema
  cases are refused by observation/consumption as `structural_damage` with
  reasons `row_count_mismatch` / `row_schema_mismatch`, exact declared/observed
  counts, preserved accurate digest fact (`rowContentDigestVerified = YES`)
  alongside consumer `contentVerificationState = Invalid`, entry invalidation
  clearing stale `rowContentVerified`, preserved retry errors without repeat
  hashing/recopy and zero exposed rows. Verified public expectations remain
  independently supplied literals; no receipt self-corroboration is accepted.
- **Failure classification and lifetime.** Confirmed structure/binding failure
  (count/schema mismatch, table-kind/view, missing/sidecar file, header
  integrity, digest/identity/binding change) refuses the affected operation,
  invalidates the affected entry/leases, preserves the original error category/
  reason/underlying error and prevents stale success reuse on the same handle;
  newly selected valid generations open through a new handle with no fallback/
  substitution. Cancellation, transient `database_in_use` contention,
  permission/context refusal and storage/resource failures (including injected
  snapshot close failure and storage I/O resource causes) are classified as
  `Unavailable`/`unchecked` with non-damaging preserved errors, never inferred
  as structural damage or digest mismatch, and retry successfully after the
  transient condition clears. Optional `NSError **` parity is tested in paired
  observations; transitions/state updates are unconditional and independent of
  the error slot. Lazy column-map IO/resource failures and capacity/unsupported
  refusals (`column_map_read_failed`, `retained_map_bytes_exceeded`,
  `column_map_too_large`) are classified before any invalidation and remain
  `Unavailable`/`unchecked` with preserved category/cause and balanced map
  reservations; confirmed digest/structure failures remain terminal and cannot
  be overwritten by later concurrent success or unavailability. Whole-publication
  metadata/node validation remains the D2B path, row content is verified per
  consumed entry, unchecked siblings inherit no verified status, combined
  selections require every entry (a bad required entry blocks combined partial
  success while healthy independent entry selection remains usable where
  existing policy permits), and the internal export-source factory/actual
  tables/enumerators consume through the same verified path. Pins, short
  publication locks, claims, one-use SQLite admission, deferred destruction,
  bounded maps and descriptor/snapshot adapter selection are retained;
  deterministic concurrent-close/cancellation barriers use bounded waits and
  balanced teardown.
- **PR #151 correction (tested source `74bbd9308`; supersedes initial
  `781f0d837`).** Independent review findings were reproduced on the reviewed
  source (27 failing checks with test-only support only in private evidence) and
  corrected within the same internal boundary: caller-owned mutable selection
  strings are captured as immutable canonical identifiers at observation and
  option intake; `-validateObservation:error:` verifies owner, publication,
  metadata validation, duplicate-free ordered selected-identity/entry
  correspondence including generation, live handle and state epoch, without
  turning validation into authorization. Temporary/capacity lazy map failures
  are classified before invalidation and terminal damage is preserved against
  later success/unavailability. Per-observation work fields use a thread-local
  account of completed verified/copied bytes on the calling thread (zero on
  reuse; concurrent operations do not contribute; partial failed attempts and
  table/SQL decoding are excluded), while cumulative handle totals remain
  separate. Test-only SQL statement counters show repeated SQL work separately
  from hashing: a verified table load executes 5 statements (2 integrity
  PRAGMAs, 1 `SELECT COUNT(*)`, 2 schema statements) per selected entry; table
  creation after an observation repeats those 5 checks plus 2 enumerator
  integrity PRAGMAs with 0 byte work; fresh observations repeat the load
  statements plus one row-file hash per selected entry; enumerators repeat 2
  integrity PRAGMAs without recount/schema statements, while full enumeration
  retains its existing one row-file hash and page/reuse reads add no bytes. No
  speculative SQL redesign or Linux/Apple/Windows adapter behavior change was
  made.
- **Compatibility and non-claims.** Ordinary v1/v2 behavior and ordinary v3
  refusal are unchanged; the verified path still refuses legacy/v1/v2 as
  `unverified_historical` and never falls back. No v3 writer, public consumer,
  CLI/serve/native surface, document save/restamp/promotion policy, layout
  identity or historical snapshot is activated; `BUG-073`, `BUG-079` and
  `BUG-080` remain open; `DESIGN-014` (including automatic adapter/snapshot-copy
  cost acceptance, delivery/context/save policy, legacy policy, error/machine
  contracts) and `DESIGN-016`/`DESIGN-017` remain pending with the owner. UI
  coverage disposition: intentionally internal/headless; no user-facing
  capability, workflow, save/reopen contract or platform parity claim changes
  (UI-104/UI-114 detailed notes updated; matrix rows unchanged).
- **Permanent tests and verification.** `MAD/MADTests/MADVerifiedResultTestBody.h`
  adds three shared test bodies (`testVerifiedAvailabilityObservationAndCountProvenance`,
  `testVerifiedAvailabilitySelectionEvidenceAndBoundaries`,
  `testVerifiedAvailabilityCancellationContentionAndResourceBoundaries`)
  registered identically by Apple, Linux and Windows wrappers, plus opt-in
  observation benchmarks (`MAD_VR_BENCHMARK=1`). Coverage includes valid empty/
  nonempty tables, metadata-only open/observation, declared-versus-observed
  count provenance, matching-digest wrong count/table kind/schema, same-count
  changed bytes after metadata-only open, missing/sidecar/substituted inputs,
  composed root/node/multiple selection, unchecked sibling, bad required entry
  and healthy independent selection, evidence disagreement/warnings,
  error:NULL parity, transient contention, injected snapshot finalization
  failure, cancellation and concurrent close, fresh-versus-reuse exact hashes/
  copies, legacy refusal and balanced pins/leases/descriptors/snapshot
  directories. Correction regressions add mutable observation/option identifier
  mutation (including unknown ID and duplicate collapse), ordered
  selection/generation tamper validation, deterministic one-shot lazy map read
  failure with error:NULL/table access, capacity refusal/retry and healthy
  siblings, overlapping-operation per-call work accounting, and test-only SQL
  statement counter assertions. A private reviewed-head failing control (tests
  plus test-only injection/counters only, no logic fixes) failed 27 checks;
  corrected source passes 1,391 checks. Verification at tested source commit
  `74bbd9308` (clean tracked source; later documentation-only commit identifies
  final PR head; initial `781f0d837` evidence retained in the original PR
  history):
  - **Linux focused Debug:** `MADVerifiedResultTests` **20 tests, 1,391 checks,
    0 failed** (phase-b image, Ubuntu 24.04.5 LTS clang 18.1.3, Debug).
  - **Linux affected regressions (Debug):** `MADDataTableFastSelectTests`
    43/1453/0, `MADDataTableRegressionTests` 79/3595/0,
    `MADPublicationIntegrityTests` 19/604/0, `MADReceiptV3Tests` 16/4042/0,
    `MADReportExporterTests` 78/1754/0.
  - **Linux ASan+UBSan focused:** `MADVerifiedResultTests` **20 tests, 1,391
    checks, 0 failed, exit 0**, no sanitizer findings (leak detection disabled
    for GNUstep harness; rebuilt through the `mad-linux:asan` compiler wrapper
    with `-fsanitize=address,undefined -fno-omit-frame-pointer` and confirmed
    ASan/UBSan symbols in the linked test binary).
  - **Linux full source-build gate:** clean detached worktree at `74bbd9308`,
    image `mad-linux:r10d3a-corr-gate` built from that clean tracked tree,
    `MAD_LINUX_IMAGE=mad-linux:r10d3a-corr-gate ./Linux/build.sh` **exit 0**:
    **100% tests passed, 0 failed out of 138** CTest targets (9 documented
    NEEDs for GNUstep/Apple-only exclusions; `MADVerifiedResultTests` 20 tests,
    0 failed).
  - **Apple iOS Simulator focused:** iPhone 17 Pro UDID
    `94952340-7629-4EBB-BBD3-6FEE068793B8`, Xcode 27.2: focused suites
    `MADDataTableRegressionTests` 78, `MADPublicationIntegrityTests` 15,
    `MADReceiptV3Tests` 16, `MADReportExporterTests/testConcurrentOfflineExportsAndPageReadsShareOneCoherentPublication`
    1 and `MADVerifiedResultTests` 20: **130 tests, 0 failures**
    (`TEST SUCCEEDED`).
  - **Native macOS verified suite:** macOS 26.7.5, Apple M4, Xcode 27.3:
    `MADVerifiedResultTests` **20 tests, 0 failures** (`TEST SUCCEEDED`),
    including `testVerifiedActiveDatabaseCoordinationAndLockPreservation` with
    its separate-process SQLite lock probe.
  - **Native Windows:** isolated tree `C:\dev\MAD-r10d3a`, build directory removed and rebuilt from scratch (libraries, engine, tests and fresh header shims), all six changed source/test files matched commit `74bbd9308` by SHA-256; `Windows/Engine/build.ps1 -SkipToolchain -NoTest` exit 0 (**138 executables, 0 failures**). Affected native suites all exit 0: `MADVerifiedResultTests` **20 tests, 1,167 checks, 0 failed** (fewer than POSIX because descriptor-only/POSIX-fork assertions are platform-conditional; Windows share-denial and snapshot-admission assertions ran), `MADPublicationIntegrityTests` 19/604/0, `MADReceiptV3Tests` 16/4042/0, `MADDataTableFastSelectTests` 43/1453/0, `MADDataTableRegressionTests` 79/3572/0, `MADReportExporterTests` 65/1368/0, smoke 0 failures. Native source build/test is distinct from hosted packaged Windows CI.
  - **Tier 0:** links 0 broken, registers passed (19 register tests OK), site facts 0 banned/moved/leaks, localization audit 0 new findings, catalog complete (1497 literal keys/30 constants), translations `--require-complete` clean, source inventories 12 frameworks/405 files, versions check passed, skill guide check 18 headers/129 anchors; receipt conformance 593 checks passed/0 failed and 14 conformance tests OK at the final docs-only PR head.
- **Paired Release performance and limits.** Paired baseline (`6412be583`) vs
  corrected tested source (`74bbd9308`), `mad-linux:phase-b` image, Apple M4
  16 GB host, CMake Release `-O3 -DNDEBUG`; retained baseline runs and three
  corrected current runs are sequential (baseline then current, not
  interleaved; nine samples per loop metric; raw logs retained privately).
  Existing default paths hashed and copied identical bytes as baseline (for
  example ledger `first_verified_access` 40,862,779 hashed / 20,430,848
  copied, 20.129 vs 20.002 ms; synthetic snapshot 20.041 vs 19.424 ms; full
  enumeration 331,603/500,000 rows with one row-file hash). Metadata-only
  open hashed 1,083/1,729 map bytes and copied 0 (2.008/2.366 ms); metadata
  observation did 0 hash/copy work (≤0.008 ms); first consumption
  observation hashed 40,861,696/3,178,496 bytes (two row-file passes per
  selected entry) and copied 20,430,848/1,589,248 snapshot bytes
  (17.872/3.287 ms), observed 331,603/20,000 rows and executed 5 SQL check
  statements for one entry or 10 for two entries (2 integrity + 1 recount +
  2 schema per selected entry). First usable table added 0 hash/copy bytes
  but repeated 7 check statements (4 integrity + 1 recount + 2 schema:
  table load plus enumerator); reuse observation did 0 bytes/0 statements;
  table row reuse did 0 bytes but repeated 2 integrity statements; fresh
  observation hashed one row file per selected entry and repeated 5/10
  check statements; full enumeration decoded 331,603/500,000/20,000 rows
  with one row-file hash per enumeration and repeated 2 integrity statements
  only (0 recount/schema). Cleanup removed every snapshot and released pins
  (`snapshot_used=1`, `removed=1`, `pins_released=1`, `close_ok=1`). Linux
  automatic resolves to the verified private snapshot (both harness adapter
  labels); default-opened handles add no full hash/copy for structural
  observation; table loads repeat recount/schema once per new table and
  enumerators repeat two integrity PRAGMAs without recount/schema statements,
  while full enumeration retains its existing one row-file hash and page/reuse
  reads add none. Test-only SQL tracing was enabled in corrected current benchmark
  runs; counts include only actual load-path check statements, not row
  SELECTs or decoding. Existing-path timing shifts were small and
  mixed-sign, including a single-run reverse-order control pair, with
  identical byte work. Residual same-inode in-place modification after the
  last verification boundary remains the disclosed D2B limit; cell values
  are not validated by structural inspection; no authenticity/keying or
  power-loss claim is made.

### R1.0D3B CLI and `serve` verified-result delivery (2026-12-29, branch `feat/r10d3b-verified-result-delivery`, base `0c090a379`, review-ready; PR #154 open with review corrections applied, not merged)

The R1.0D3B assignment integrates the merged D3A observation and consumption
boundary into the existing CLI and `serve` machinery without activating public
receipt v3 reading or writing. Base revision:
`0c090a3796abb7ce2191eac4e721b68b7289360a` (PR #152 merge, after PR #151 merged
D3A at `bfae2a299`; implementation/test commits `82206e884`, `e93f2e50e`,
`d93211555`, localization follow-up `a4721a993`, test-only commits
`8ed6b0302`/`258b6daf4`/`36d66e137`, Windows harness-link fix `8f8c12601`,
Windows harness binary-stdio fix `cba0d2882`, PR #154 review-correction
commits `7932e8238`/`c98afa25b`/`cb0ab5f7e`, plus a documentation-only delta). Scope remains intentionally
internal/test-only: no shipping option, environment switch, hidden flag or
provisioning path enables v3; ordinary `mad` still refuses v3 and preserves
v1/v2/legacy and session behavior.

- **Shared handoff and operation projection.** `CLI/Source/Commands/MADCLIVerifiedDelivery.{h,m}`
  wraps a trusted-caller `MADVerifiedResult` handle for one document/session and
  produces immutable operation views. Inspection exposes a declared-only
  metadata projection (declared count; observed count nil/unknown,
  structure unobserved, content unchecked, no consumption permission) even when
  the handle retains earlier verified facts; structure and consume observations
  report observed structure/count/content and consumption permission plus
  operation-local `reusedCurrentVerification` and map/row/snapshot work deltas,
  distinguishing checks performed now from retained facts without new public
  fields. CLI/`serve` handlers project views through the existing
  writers and `MADReportExportSource` verified tables: CLI `result`
  (summary/rows/data-file/CSV/JSON/NDJSON/table/text), `inspect` availability,
  and data-format `export` (CSV, JSON including exact `mad.report/2`, text);
  serve `open` binding, `node-result` summary/rows/exact, reviewed-generation
  `export`, and session close/cleanup. Rendered layout/PDF/HTML/JSON-report
  verified export is refused (`E_UNSUPPORTED`/exit 6 CLI; export-failed code 5
  serve).
- **Identity, boundaries, and effects.** Delivery binds the requested document
  path/fingerprint, query/root identifier, publication/generation, parameter
  declaration digest and normalized values, and the trusted caller's evidence;
  incompatible, missing, mismatched or malformed evidence refuses before any
  result output. Fresh verification is requested at full-result/export
  boundaries; the document-bound export source reuses that current verified
  snapshot without a second whole-file hash for the same boundary, while
  operation-boundary revalidation checks live handle/entry/epoch/lease state
  without hashing. Pins and leases remain owned by the handle through the last
  read; reviewed generations refuse substitution and pinned files remain
  readable where snapshot isolation permits. File destinations use the existing
  exporter atomic staging and preflight collision/document protection; JSON
  stdout spools without partial-success payloads, NDJSON reports rows emitted
  and an error record, and CSV/NDJSON streaming failures report accurate
  nonzero exits and diagnostics for already emitted, non-retractable bytes.
  Errors map to existing CLI/serve vocabulary (`E_GENERATION`/4,
  `E_OUTPUT`/5, `E_CANCELLED`/130, `E_STALE`/4, usage/conflict/
  unsupported) with category-derived safe messages that never include paths,
  credentials or row data.
- **PR #154 review correction.** Independent review of PR #154 found four
  delivery defects; each was reproduced before correction and is now covered
  permanently. (1) Verified serve `node-result` and `export` resolve each
  request's parameter values through the existing alias/declaration/
  normalization resolver and compare them with the trusted delivery binding
  before summary, row access or export. Mismatched, malformed and duplicate
  alias requests refuse with code 4 and no result, staging debris or sentinel
  change; matching and omitted values continue to work on the same handle, and
  the check never loads an ordinary publication. (2) A successful serve
  refresh, write or Save As retires the old verified delivery to an explicit
  `E_GENERATION` refusal (close/shutdown and other handles remain usable);
  `apply-connection` after attachment and an active open source override are
  refused or not bound for the verified selection. (3) Verified CLI `export`
  without `--cached` or `--generation` refuses the unsupported live request
  (`E_UNSUPPORTED`/6) before binding, output or source access while ordinary
  live export still refreshes. (4) Verified `result --json` stdout runs final
  revalidation after serialization into the private spool and before copying
  bytes to stdout, so a post-serialization failure emits exactly one error
  envelope with no rows, success prefix, spool residue or leaked ownership.
  Repeated serve summaries still reuse verified state without new row/map/
  snapshot byte work; full serve rows are collected into an array before one
  response (existing cost; streaming CLI paths remain row-streamed; no
  pagination change).
- **Test-only provisioning and public activation boundary.** Synthetic v3
  publications and independently supplied evidence are provisioned only by the
  test-only compiled `CLI/Tests/MADVerifiedDeliveryHarness.m` entry (`mad-verified-delivery-harness`),
  opt-in through Linux `-DMAD_TEST_HOOKS=ON`, Mac `MAD_TEST_HOOKS=1`, or
  Windows `-VerifiedDeliveryHarness`. The harness calls the real production
  parser/handlers/writers and serve loop through
  `MADCLIMainWithVerifiedDeliveryProvider`; ordinary builds and the shipping
  `mad` never compile or install the harness and expose no CLI option,
  environment switch, hidden flag or provisioning path that supplies a
  provider: `MADCLIMain` invokes the shared dispatcher with a nil provider, so
  fixture/evidence provisioning is unreachable from the shipped executable.
  Public v3
  consumption/writing, native consumption, save/context integration, layout
  identity, historical snapshots and rendered verified delivery remain
  deferred; `BUG-073`/`BUG-079`/`BUG-080` remain open and
  `DESIGN-014`/`DESIGN-016`/`DESIGN-017` remain owner decisions.
- **Verification (PR #154 correction; compiled production/CLI source
  `cb0ab5f7e`, whose CLI delta from `a4721a993` is correction commits
  `7932e8238`/`c98afa25b`; final 205-check acceptance script `cb0ab5f7e`; final
  documentation-only delta).**
  - **Linux R1.0D3B process suite:** `CLI/Tests/run-result-integrity-r10d3b-tests.py`
    **205 passed, 0 failed** on Debug candidate `mad` + harness at `cb0ab5f7e`
    content (the earlier 152 cases plus per-request serve parameter binding,
    refresh/write/source-override transitions, CLI live vs cached/pinned
    verified export, and deterministic final JSON stdout validation failure;
    independent Python expectations).
  - **Linux focused ASan+UBSan:** same 205 checks with instrumented harness
    (`-fsanitize=address,undefined -fno-omit-frame-pointer`, leak detection
    disabled for GNUstep), **205 passed, 0 failed, no sanitizer findings**.
  - **Linux existing regressions (Debug, corrected source):** R1.0A **535/0**,
    R1.0B **457/0**, CLI surface **285/0**, `serve-protocol.py` **493/0**;
    final clean source-build gate at `cb0ab5f7ee3a4dd51223fb0f3bb87ebd4884fe7a`
    (`mad-linux:r10d3b-corr-gate`, `./Linux/build.sh`, build identity commit
    `cb0ab5f7ee3a4dd51223fb0f3bb87ebd4884fe7a` dirty=false):
    **138/138 CTest targets passed, 0 failed, exit 0** (9 documented NEEDs, 12
    report items; `MADVerifiedResultTests` 20/0).
  - **Native macOS:** final candidate normal CLI + harness from corrected source
    (macOS 26.7.5, Apple M4, Xcode 27.3; stdin `/dev/null` enables descriptor
    path) **205 passed, 0 failed**, including descriptor and owner-private
    snapshot adapters. The PR #154 correction changes CLI sources only; the
    focused Xcode MCP shared-engine results remain tied to production engine
    source `a4721a993`: native macOS **255 passed, 0 failed**
    (`MADVerifiedResultTests` 20, `MADPublicationIntegrityTests` 15,
    `MADDataTableRegressionTests` 78, `MADReceiptV3Tests` 16,
    `MADReportExporterTests` 108, `MADDocumentTests` 18) and Apple iOS
    Simulator (iPhone 17, iOS 27.3) **245 passed, 0 failed**
    (`MADPublicationIntegrityTests` 15, `MADDataTableRegressionTests` 78,
    `MADReceiptV3Tests` 16, `MADReportExporterTests` 108, `MADDocumentTests`
    28); macro-generated `MADVerifiedResultTests` were discoverable only on
    native macOS through the MCP list (covered there and on Linux/Windows).
  - **Native Windows:** corrected isolated snapshot commit
    `07cfaa94a13ac63da6fdfc99b653ef307727e760` (all 24 changed files matched
    corrected-content SHA-256, 0 mismatches; Windows 11 Enterprise Evaluation
    10.0.26300 AMD64, clang/lld 20.1.8, GNUstep x64 Release). A clean
    `Windows/Engine/build.ps1 -SkipToolchain -NoTest -VerifiedDeliveryHarness`
    rebuild exited 0 with **138 executables, 0 failures**; the extended R10D3B
    process suite passed **205/0**, including Windows binary-stdio CSV checks.
    Earlier affected engine suites ran at pre-correction snapshot `71a82df5`
    (engine sources unchanged by the correction): `MADVerifiedResultTests`
    20/0, `MADPublicationIntegrityTests` 19/0, `MADReceiptV3Tests` 16/0,
    `MADDataTableFastSelectTests` 43/0, `MADDataTableRegressionTests` 79/0,
    `MADReportExporterTests` 65/0, smoke 0. A normal
    `-SkipToolchain -NoTest` rebuild without `-VerifiedDeliveryHarness`, after
    moving the harness executable/object/rsp aside, did not recreate them
    (normal builds exclude test provisioning).
- **Paired Release performance (same host/image, `-O3 -DNDEBUG`; localization
    follow-up `a4721a993` changes six error-message literals only and was not
    remeasured):** baseline `0c090a379` vs candidate `d93211555` ordinary CLI paths (200,000-row
    ledger and 1,000-row composed; 5 samples across alternating-equivalent
    fresh-cache runs) were mixed-sign within noise (for example ledger result
    JSON 2.327 s → 2.394 s, CSV file 3.104 s → 2.883 s, exact JSON 6.213 s →
    6.178 s; composed root summary 39.5 ms → 38.5 ms; serve repeated summary
    3.09 ms → 3.05 ms), with byte-identical CSV/exact JSON outputs and
    semantically identical JSON rows. Verified delivery added the expected
    checked snapshot/hash work and stayed within a few percent of ordinary
    paths (ledger result JSON 2.482 s, CSV 3.018 s, export CSV 3.458 s, exact
    JSON 6.380 s; composed root summary 55.5 ms) while reusing verified state
    on repeated summary requests (serve summary 2.79 ms, zero new row/map/
    snapshot bytes after first request) and hashing one row-file length per
    fresh row boundary rather than per row/page; all handles closed with pins,
    leases and snapshots released. No new benchmark campaign was run for the
    CLI-only PR #154 control-flow corrections: a corrected-harness probe
    measured identical cumulative verified bytes for one versus two serve
    summary requests on the same handle (row bytes 32,768, map bytes 1,424,
    snapshot bytes 16,384; retained map bytes 0 after close), confirming
    repeated summaries still avoid rehashing. Full serve rows are collected
    into an array and then serialized as one response (existing cost);
    streaming CLI paths remain row-streamed; no pagination work was added.
    Raw private evidence retains full samples; curated public evidence is in
    the PR artifacts.
- **Merge reconciliation:** PR #154 was merged at
  `d6867762bfdf18a3ffffbf19c4be348a02e57a09` (base `0c090a379`, reviewed head
  `db36ca439`, tested source ancestor `cb0ab5f7e`); R1.0D3C is based on that
  merged revision.

### R1.0D3C result compatibility, save/restamp guards and age clock (2026-12-29, branch `feat/r10d3c-result-compatibility`, base `d6867762b`, review-ready; not merged)

R1.0D3C adds the shared compatibility decision behind “can this report still
use these rows?” without activating a v3 writer or public v3 consumption.

- **Execution-definition projection.** `MAD/Source/MADExecutionDefinition.{h,m}`
  implements deterministic `MAD-EXECUTION-DEFINITION-V1` for classic,
  composed and MADQL definitions. Canonical binary encoding uses nil/empty
  distinct strings, explicit booleans/int64/sequences/optionals and generic
  values with no locale or object descriptions; fixed vectors computed by an
  independent reference encoder match on Apple, Linux and Windows (see
  verification below), and presentation-only data-field display text,
  document revision and layout presentation properties are excluded. Query
  fields, ordering, filters, joins, groups, sort, active projection,
  parameter declarations, composition node closure/required-node plan and
  stored source configuration are included; unreadable/ambiguous definitions
  return nil/unavailable and never match.
- **Effective source context and compatibility.** `MAD-EXECUTION-SOURCE-CONTEXT-V1`
  observes real SQLite relative resolution and MADQL descriptors offline;
  per-source canonical descriptors allow a trusted internal caller to derive
  opaque source tokens without normalizing away the resolved location.
  Compatibility comparison reports existing receipt categories
  (`definition_incompatible`, `context_incompatible`, `inconsistent_metadata`),
  unavailable evidence, and `presentation_only_revision_difference`.
  `MADExecutionProvenance` and `MADExecutionPreviewPromotionCreate` separate
  execution identity/time from publication identity/time; a complete preview
  yields a new-publication plan preserving `executionIdentifier`/`executedAt`,
  while missing provenance/time, invalid ordering/identity and changed
  definition/source refuse with no writer or file mutation.
- **Shipping save path / BUG-084.** Reproduced on baseline with the real UIKit
  `MADocument` save API: a classic active-field binding edit restamped the
  legacy receipt and kept old rows `resultVerified` after reopen/export; v3,
  unknown and malformed receipt variants were temporarily replaced and restored
  (inode/mtime changed). Candidate `MADocument` captures the execution-definition
  digest with the result and refuses restamp unless the current projection
  matches; `MADDocumentExecution` validates the complete candidate legacy
  receipt before write and refuses unsupported/malformed receipts before any
  replacement. Presentation-only legacy restamp remains as the permitted v1/v2
  behavior; classic filter/field-binding edits, Save As relative-source rebind
  and unsupported-receipt guards have real-save controls. `BUG-084` remains
  open pending merge and MADQL same-path authoring reachability (`madql apply`
  refuses `--out` equal to `--against`; tested edits use the new-path apply and
  reopen/refresh path).
- **Internal v3 ownership and tests.** The extended test-only harness derives
  definition/source facts from the real document and trusted synthetic context
  tokens; test-only provisioning/derivation never enters the shipping `mad`.
  Presentation-only same-path write preserves receipt/map/row bytes/inodes/times
  and execution/publication IDs/times; fresh trusted selection reuses A with
  the revision warning; changed equal-count definition, context/source tokens,
  parameter values/declarations, omitted required nodes and missing/corrupt
  evidence refuse before output/provider contact/deletion with distinct
  categories; `execution=360s/publication=60s` accepts at 3600s, refuses at
  180s/1s, preserves `publishedAt`, invalid execution-after-publication metadata
  refuses, and ordinary v1/v2 controls stay publication-time based.
- **Compatibility review.** No persistent format, public response field or new
  public v3 flag changed; fixed projection bytes are platform-independent; v1/v2
  documents/readers retain behavior; v3 receipts remain immutable and unknown
  projections refuse reuse. No SQL equivalence engine, credential policy,
  offline authorization claim or policy change is introduced.
- **Verification and performance.** Final tested source tree is
  `bcc1143603f3a4a6bc0ef0e2029e0ea64e8e9067` (base `d6867762b`); later commits
  are documentation-only and change no source or test file. Production source
  is unchanged from `63641491a`, which differs only by the Windows test-fixture
  SQLite path fix in `MAD/MADTests/MADExecutionDefinitionTestBody.h`.
  - Linux Debug: D3C 127/0/0, D3B 205/0/0, shared `MADVerifiedResultTests` 22
    tests / 1,434 checks; affected engine suites `MADReceiptV3Tests` 16/0,
    `MADPublicationIntegrityTests` 19/0, `MADDataTableRegressionTests` 79/0,
    `MADReportExporterTests` 78/0, `MADHeadlessDocumentTests` 8/0; ordinary
    R10A 535/0, R10B 457/0, CLI surface 285/0, serve protocol 493/0, MADQL
    document 319/0.
  - Linux ASan/UBSan (leak detection disabled for GNUstep): D3C 127/0/0, D3B
    205/0/0 and shared 22/1,434, no sanitizer findings.
  - Linux clean full source gate at `bcc114360` (`MAD_LINUX_IMAGE=mad-linux:r10d3c-gate
    ./Linux/build.sh`, build identity commit `bcc114360`, `dirty=false`):
    138/138 CTest targets passed, 0 failed (9 documented NEEDs, 12 report
    items).
  - Apple Xcode MCP: iOS Simulator (iPhone 17, iOS 27.3) six affected suites
    272/0 at `63641491a` and final shared `MADVerifiedResultTests` 22/0 at
    `bcc114360`; native macOS six suites 257/0 at `63641491a` and final shared
    22/0 at `bcc114360`.
  - Native Windows source build from a `git archive` snapshot at `bcc114360`
    (all 4,252 tracked-file SHA-256 hashes matched): 138 executables, 0
    failures; `MADVerifiedResultTests` 22/0, `MADPublicationIntegrityTests`
    19/0, `MADReceiptV3Tests` 16/0, `MADDataTableFastSelectTests` 43/0,
    `MADDataTableRegressionTests` 79/0, `MADReportExporterTests` 65/0, smoke 0
    failures; D3C 127/0 and D3B 205/0 process suites. A normal build without
    `-VerifiedDeliveryHarness` succeeded and contained no harness executable,
    response or object. Build-info commit is `unknown` because the snapshot
    has no `.git`; source-tree hashes establish the revision.
  - Receipt v3 conformance: 593 checks passed, 0 failed; 14 checker tests OK.
    Tier 0 register checks plus 19 tests, links, site facts, localization
    audit, catalog sync, translation checks, source lists (12 frameworks/406
    files), MAD skills, versions and `git diff --check` are clean.
  - Matched Linux Release performance (baseline `d6867762b` versus candidate
    production tree `63641491a`, identical production/CLI/harness code to the
    final tested tree; 5 samples): first summary median 47.832 versus 47.771 ms
    (RSS 56,128 KiB both); first rows 48.104 versus 48.226 ms; repeated
    same-handle serve inspection 1.925 versus 1.910 ms/request over 50 requests
    with identical row/map/snapshot byte counters and no retained growth;
    presentation-edit same-path serve write 9.618 versus 8.930 ms. Candidate
    projection scaling at 4/16/64/128 fields was 305.6/952.6/3,554.4/7,051.6
    us per snapshot (linear); source context stayed constant near 50 us and
    digests remained identical after removing the source database. Linux
    Release only; native Apple/Windows save timing was not separately
    benchmarked. The save guard computes the definition outside the lock and
    reads receipt/column-map metadata before writing (no row walk); the
- **PR #155 review correction (2026-12-29, branch
  `feat/r10d3c-result-compatibility`, reviewed head `7b967df5d`, tested source
  `c95fa847b5e2fd54c55e3b9d306453f74f5fea2d`; not merged):** independent review
  identified three correction areas; each was reproduced on the reviewed tree
  before correction and re-verified on the corrected source (later commits are
  documentation-only).
  - **Legacy receipt JSON types.** The same-path restamp comparison sent
    `isEqualToString:` to unchecked `generation`/`definitionSha256` values; a
    present JSON null or number raised `NSInvalidArgumentException` through the
    real UIKit save path (pre-existing on the base). Both fields are now
    validated as strings before comparison or mutation under the existing lock,
    preserving the previous binding and full candidate checks. Real iOS
    save/reopen tests cover generation-null, definition-integer and combined
    variants (red evidence: `NSNull`/`__NSCFNumber` exceptions on the reviewed
    tree; green: no exception, persisted edit, no verified result or stale
    cached export, and unchanged receipt bytes/inode/mtime), alongside the
    preserved valid legacy restamp control, version refusals and classic
    field-binding/filter cases.
  - **Coherent preview evidence and session overrides.** The positive preview
    test previously combined source identity key id 64 `1`s with context key id
    64 `3`s, which receipt-v3 validation rejects; it is now a negative
    regression with coherent trusted tokens for the positive case.
    `completeForPublication` enforces observed source facts in defined order
    (driver token at each position), source key-id/context-key coherence,
    definition-snapshot declaration agreement, a required fingerprint when
    declared and no fingerprint when undeclared, and refuses an active session
    source override. Direct source-context comparison reports an active
    override as unavailable evidence
    (`session_source_override_evidence_unavailable`) because the stored
    snapshot records only the override-present flag; the offline test proves
    two different session endpoints share the stored digest yet refuse
    compatibility/promotion, while clearing the override restores compatible
    stored context. #154's serve verified-binding override refusal is preserved;
    no credential persistence, writer or identity provider was added.
  - **Owning database association.** The reviewed projection serialized
    database records and queries separately without their association;
    rebinding the reachable leaf `invoices` of a composed document to the
    same-driver `rates` database (identical schema; fixed database
    inventory/IDs/fields/query text) left the definition digest, source-context
    digest, node plan and root projection shape unchanged and let the D3B
    harness authorize the old publication while real refresh executed different
    rows. Each classic/composed query projection now records
    `optionalInt(owningDatabaseID)` after `query.identifier` (scheme and header
    grammar updated). An independent Python reference encoder reproduces the
    prior fixed vector
    `02e9aa6dc9779b104ad8bb4584fa55185606475b32aa074c9e86e00e7802f1b4` and
    yields the new fixed vector
    `721d9216e24d1846b57588a601ca702650540627a3872b38c0e91a20ccb4ee40`;
    shared tests pin the vector and digest sensitivity to leaf rebinding, and
    the D3C process suite (through a test-only harness rebind mode) verifies
    stale-delivery refusal, real rebound rows, the unchanged original control
    and a new identity positive control.
  - **Corrected verification (tested source
    `c95fa847b5e2fd54c55e3b9d306453f74f5fea2d`, clean):** Linux Debug: shared
    `MADVerifiedResultTests` 22 tests/1,463 checks, receipt 16/4,042,
    publication 19/604, exporter 78/1,754, data-table 79/3,595, headless
    document 8/42; D3C 139/0/0, D3B 205/0/0. Linux ASan/UBSan (leak detection
    disabled for GNUstep): shared 22/1,463, D3C 139/0/0, D3B 205/0/0, no
    sanitizer findings. Clean full Linux gate (`mad-linux:r10d3c-corr-gate`,
    build identity commit c95fa847b, dirty=false): 138/138 CTest targets, 9
    documented NEEDs, 12 report items. Apple iOS Simulator (iPhone 17, iOS
    27.3): `MADDocumentTests` 33, `MADVerifiedResultTests` 22,
    `MADReceiptV3Tests` 16, `MADPublicationIntegrityTests` 15 = 86/0. Native
    macOS: the same four suites 18+22+16+15 = 71/0. Native macOS CLI + compiled
    harness process suites (closing the prior local gap): D3C 139/0/0 and D3B
    205/0/0. Native Windows source build from a git-archive snapshot verifying
    all 4,252 tracked-file SHA-256 hashes plus the 7 changed files against
    c95fa847b (pinned C-library cache reused from the same pinned build): 138
    executables, 0 failures; smoke 0 failures; shared 22/0, receipt 16/0,
    publication 19/0, exporter 65/0, data-table 79/0, headless document 10/0
    with 7 existing needs; D3C 139/0/0, D3B 205/0/0. Receipt v3 conformance
    593 checks passed/0 failed and checker tests OK; Tier 0 checks clean
    (links, registers + tests, site facts, localization audit/catalog/
    translations including --require-complete, source lists, skills, versions,
    git diff --check).
  - **Compatibility review.** No persistent format, public response field,
    public v3 activation/writer or credential policy changed; v1/v2 documents
    and receipts keep behavior; the projection grammar change is internal and
    unshipped (v3 writer inactive), with the independent vector updated in
    header grammar, design/register records and tests. Performance measurements
    were not repeated because the fixes touch only constant-size per-query
    projection bytes and small fixed validation loops (no row walk, query
    execution, cache or rendering hot path); prior paired Release evidence
    remains applicable.

## 7. Non-authorization

Recording D1–D4 and the R1.0 findings does not authorize:

- production source, test, format, UI or script changes;
- a new file extension, persistent format or change to default save behavior;
- new legacy readers, migration infrastructure or compatibility commitments;
- implementation of R1.0A–R1.0E or later stages;
- automatic remediation of any recorded BUG, DEBT or DESIGN entry.
