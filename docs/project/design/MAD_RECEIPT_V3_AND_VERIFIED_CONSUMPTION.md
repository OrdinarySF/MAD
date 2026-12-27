# Receipt v3 and verified result consumption — proposed architecture

**Status:** proposed architecture and specification for owner and Engineering
Director review. **Not approved; not implemented.** Nothing in this document
authorizes production source, test, persistent-format, UI, CI or dependency
changes until the owner approves the relevant decisions and a later assignment
authorizes implementation (R1.0D/R1.0E). The owner-approved directions remain
those recorded in [`MAD_RESULT_INTEGRITY.md`](MAD_RESULT_INTEGRITY.md) §1–§4
(D1–D4).

**Base revision:** `bef96a590` (merge of PR #141; R1.0B). The production and
test source tree at `bef96a590` is identical to the R1.0B tested revision
`6194f8655`; only `docs/project/registers/BUGS_FIXED.md` differs (the unrelated
history restoration in `24f1b06`).

**Design branch:** `design/r10c-result-publication-integrity` (documentation
only; not merged).

**Related records:** [`MAD_RESULT_INTEGRITY.md`](MAD_RESULT_INTEGRITY.md),
[`MAD_LAYOUT_CACHE.md`](MAD_LAYOUT_CACHE.md),
[`MAD_REFRESH_PUBLICATION.md`](MAD_REFRESH_PUBLICATION.md),
[`../registers/BUGS.md`](../registers/BUGS.md) (`BUG-073`, `BUG-079`,
`BUG-080`, `BUG-081`, `BUG-082`), [`../registers/TECHNICAL_DEBT.md`](../registers/TECHNICAL_DEBT.md)
(`DEBT-016`–`DEBT-019`), [`../registers/DESIGN_ISSUES.md`](../registers/DESIGN_ISSUES.md)
(`DESIGN-008`, `DESIGN-014`–`DESIGN-016`),
[`../registers/UI_COVERAGE.md`](../registers/UI_COVERAGE.md) (`UI-104`,
`UI-114`).

**Decision-status labels used below:**

- **Owner-approved direction** — already recorded by the owner in R1.0G
  (`MAD_RESULT_INTEGRITY.md` D1–D4); this document builds on it but does not
  reopen or extend it.
- **Engineering Director recommendation** — this document's proposed choice,
  supported by the current source and the private R1.0C measurements; awaits
  owner approval.
- **Experimental observation** — measured or observed on 2026-12-27 with
  synthetic data in the private evidence directory
  (private R1.0C evidence package); not a production
  estimate or a cross-environment guarantee.
- **Proposal awaiting approval** — normative design detail that must be
  approved before R1.0D/R1.0E implementation.

---

## 1. Current publication lifecycle and authority (source at `bef96a590`)

### 1.1 Artifacts: authoritative and derived

| Artifact | Authority | Created / finalized | Owner, lifetime, location | May change after publication? | Why |
|---|---|---|---|---|---|
| Portable `.mad` archive and its `StoreContent/store.sqlite` | Authoritative for **definition, layout and source configuration**; never rows | Authored/saved by explicit save flows | User-owned `.mad` file; opening/rendering/exporting never saves it | If the user explicitly saves; otherwise stable | Receipt `definitionSha256` is SHA-256 of the `.mad` file bytes; a changed document makes the publication stale (`E_STALE`) |
| Published row database `<generation>.maddb` | **Authoritative materialized result rows** and their physical SQLite representation | Written to a staging generation by `MADDataTableFast` / SQLite during refresh; committed row data finalized when `endBulkInsert` commits; fsynced by the publication transaction before receipt commit | Owned by one publication generation; shared cache directory (`~/Library/Caches/<namespace>` on macOS, GNUstep user cache on Linux, Windows user cache); named by UUID generation token | **No MAD path rewrites it**; same-user external processes or damaged storage can; prune deletes it when the generation is unreferenced and unprotected | Immutable publication input under the D3 objective; read-only connections never write; see §1.3 |
| Retained column map `<generation>.mdcache` | Authoritative **metadata** for that generation (ordered physical keys, column metadata, row file name, row counter, sort/group metadata) | Staged with the generation; copied/fsynced by publication; receipt names it | Same cache directory; retained per generation | **No MAD writer**; externally mutable; prune deletes map first | Drives SQL column selection and row-file binding; not content-bound in v1/v2 (BUG-073/078) |
| Stable column map `<cacheNamespace>.mdcache` | Commit pointer / legacy compatibility map for the current publication | Written to a prepared sibling, atomically replaced under the publication lock; fsynced; its SHA-256 is recorded in the marker while pending | Shared cache directory; one per document cache namespace | Replaced atomically on each publication; stable map from an older cached namespace is disposable | Legacy/pre-receipt readers use it; modern readers use the retained map named by the receipt. Not hash-bound by the v1/v2 receipt |
| Receipt `generation.json` | Authoritative **generation identity, definition/parameter binding, declared columns, row counts, nodes, sources** | Written atomically and fsynced under the publication lock after the stable map replacement; last commit step before the committed marker | Shared cache directory; one current receipt | Replaced atomically on publication; rollback snapshot restores it on in-process commit failure | v1 unparameterized, v2 parameterized (`parameterDeclarationDigest`, `parameterValueFingerprint`); strict field sets; no content binding |
| Format marker `publication-format.json` | Commit-state helper; distinguishes interrupted publication from genuine legacy when the receipt is absent | `pending` before stable-map replacement; `committed` after receipt write | Shared cache directory | Replaced during each publication/rollback | A committed marker or retained modern map without a receipt is invalid; a pending marker with a legacy prior format and matching prior stable-map digest permits the legacy compatibility path |
| Durable pins, staging leases, publication lock, parameter key | Coordination / security metadata | Created on selection, staging, publication or first parameterized publication; lock is `flock`/`LockFileEx`; key is a per-cache 32-byte secret (mode 0600) | Shared cache directory | Pins/leases live for an operation or process; lock is never unlinked; key changes only if externally removed (then v2 verification fails closed) | Pins protect from prune, **not** from modification; key never enters documents/receipts |
| Telemetry sidecar `<generation>.telemetry.json` | Optional derived diagnostic; not an integrity input | Written before publication; removed on failure | Shared cache directory; 0600 | No MAD writer after publication; prune removes with generation | Lenient parsing; ignored if malformed or mismatched |
| Derived layout caches `*_v2_<identityDigest>.madac` | **Derived**, disposable | Written transactionally by `MADReportFormatter` when formatting; shared namespace or operation scratch | Shared cache directory or export/preview scratch | Rewritten/rebuilt/deleted at will by the formatter | Identity currently includes generation token, row count, schema, definition, platform, locale, geometry, render node — **not row content** (§7; BUG-080) |
| Session preview cache | **Session-only**, unpublished | `beginRefreshResultWithError` in a private temp session directory; no receipt | Process/temp directory | Disposable with session | Labelled `session`; never verified publication |
| MADQL private workspace | Operation-owned scratch | `MADQLExecutor` SQLite workspace (`journal_mode=OFF`, temp store file) | Operation; cleaned on completion | Disposable | Published MADQL rows are staged into a normal generation and committed through the same transaction; only the root result is published (`installingNodeResults:nil`) |
| Export staging `.mad-export-<uuid>-<pid>-<startToken>.part` | Disposable output staging | Created beside destination; atomic rename only after full success | Destination directory; dead staging cleaned on next export | Disposable | Preserves pre-existing destination on failure/cancellation |

### 1.2 Publication transaction (as implemented)

`MADPublicationCommitPendingResultWithHooks` (`MAD/Source/MADPublicationReceipt.m:1606–1941`)
is the single publication transaction used by ordinary, composed and MADQL
refreshes:

1. Stage the root map with `cacheWithUrl:`; verify the staged map reads back and
   the staged row database is a regular file.
2. Write the telemetry sidecar outside the lock.
3. Prepare the new stable map in a hidden sibling file; fsync it.
4. Acquire the shared publication lock. Compute `definitionSha256` from the
   `.mad` file inside the lock; run optional caller commit validation; snapshot
   the stable map, receipt and marker for rollback.
5. Refuse to update a cache with modern state when the document cannot write
   receipts. Write marker `pending` with previous format/stable-map digest.
6. Atomically replace the stable map; fsync the file and parent directory.
7. `MADReceiptWriteReceiptForResult`: copy/fsync retained maps, fsync each row
   file, build root/node column entries, compute parameter identity (v2), build
   the manifest, validate it against the document and files, write
   `generation.json` atomically with fsync and parent-directory sync. Write
   marker `committed`.
8. On any failure after step 6, restore the snapshots and remove attempted
   generation files; on failure after rollback itself fails, report the
   possibly committed generation. On success, install the result in memory,
   prune unreferenced generations under the same lock (protecting pins, leases,
   current/previous manifest generations and stable/previous-stable files), end
   staging leases, run the commit observer.

### 1.3 Finalization, journal modes and immutability (source inspection + experiments)

- **Writer finalization.** A staged row database is created by `MADDataTableFast`
  (`reopenDbConnectionWithError:`, `MADSqlite3/Source/MADDataTableFast.m`),
  opened `SQLITE_OPEN_READWRITE|SQLITE_OPEN_CREATE` (inserts) and shared-cache
  read/write (selects). `createIndex` runs in `-beginBulkInsert` **before** rows
  are inserted (`MADQueryCacheIndexCreate`). `MADDatabaseSqlite3 -beginBulkInsert`
  runs `PRAGMA journal_mode=WAL` then `PRAGMA journal_mode = MEMORY`,
  `PRAGMA synchronous=OFF`, begins a transaction; `-endBulkInsert` commits, restores
  the default sync mode, finalizes the insert statement and calls
  `sqlite3_close_v2` on the insert connection. **The row bytes are logically
  finalized when that commit/close returns**; no write statement is executed
  against the public generation afterwards. The `databaseForSelects` handle is
  opened with read-write/create capability during writing and remains open until
  the table is closed; MAD only prepares SELECTs on it, but R1.0D must close all
  writer-capable handles (or use a read-only select connection) before computing
  a content digest.
- **Publication fsync.** `MADReceiptWriteReceiptForResult` fsyncs every root/node
  row file (`MADPublicationSyncPath`, read-only descriptor + `fsync`/`FlushFileBuffers`)
  and each retained map before writing the receipt. The receipt and stable map
  are atomically replaced and fsynced with their parent directory.
- **Journal/WAL/sidecars observed.** A freshly published 331,603-row generation
  has header bytes 18/19 = `1,1` (rollback-journal format; no persistent WAL),
  `journal_mode=delete` on a read-only connection, page size 8192, page count
  2494 (`8192 × 2494 = 20,430,848` bytes), `quick_check=ok`, no
  `-journal`/`-wal`/`-shm` sidecars after publication or after reads/exports;
  the row file SHA-256 is unchanged before and after cached reads and CSV export
  (§4; private measurement JSON). R1.0 F-01/F-02/L-07/W-07 observed the same
  on macOS, Linux and Windows.
- **Readers do not write.** Published results are loaded by
  `MADDataTableFast -loadFromCacheWithUrl:` with `readOnlyCache = YES`, which opens
  `SQLITE_OPEN_READONLY` connections (`prepareForReadOnlyCache`,
  `reopenDbConnectionWithError:`). Integrity checks use read-only pragmas
  (`page_size`, `page_count`, `table_xinfo`, `table_list`/`sqlite_master`,
  `SELECT COUNT(*)`). Schema/cell validation never creates tables, indexes or
  sidecars. Layout caches are separate `.madac` files. Maintenance/prune only
  unlinks unreferenced generation files; it never rewrites the current row file.
- **No legitimate post-publication writer.** No reader, exporter, index
  creation, `VACUUM`/`ANALYZE` or maintenance path in the current tree opens a
  published `<generation>.maddb` for writing. `removeAllObjects`/`vacuumCacheDb`
  are staging-only. Prune deletes unreferenced files only and is ordered
  map-first then row then telemetry, leaving a row orphan if the map unlink
  fails (safe: the receipt no longer validates that map).
- **Hazards that remain.** External same-user processes, backup/restore tools,
  antivirus or storage faults can change a published file in place; a pin does
  not prevent that. A SQLite hot journal or WAL sidecar appearing beside a
  published row file would mean the file is no longer the finalized bytes; v3
  verification must refuse sidecar presence rather than let SQLite attempt
  recovery on a "verified" file. The publication commit order currently replaces
  the stable map before the receipt, so a process crash between those steps can
  leave the stable map naming a generation whose receipt was never committed
  (durability window recorded in DEBT-016); §2.7 proposes a v3 order that makes
  the receipt the commit point.

### 1.4 Read, selection, pinning and consumption (as implemented)

- **Selection and pinning.** `MADDocumentExecution -loadPublishedResultWithParameters:`
  holds `MADPublicationWithLock` while it: reads/validates the receipt (identity,
  definition fingerprint, parameter binding, map agreement, file presence, row
  count representation); pins the root generation and every node generation
  (`MADPublicationPin pinGeneration:...alreadyLocked:YES`); verifies the
  generation `MADPublicationVerifyGeneration`; loads each retained map and
  validates physical schema/count/types/cells (`MADDataTableFast` + R1.0B
  query-scoped schema checks); installs the result and releases the lock while
  keeping durable pins until replacement/close.
- **CLI `result`/`inspect`/`export`.** `MADCLILoadCurrentReceipt` pins all
  generations in the current receipt under the lock and installs the root from
  its retained map; `MADCLIApplyGenerationPin` selects an explicit
  `--generation` (must belong to the requested root/node and current receipt).
  `MADReportExportSource -registerProtectedResultWithError:` pins durable UUID
  generations before streaming rows; legacy/session numeric identifiers are
  protected in-process only. Exports stage beside the destination and replace
  atomically only after full success; stdout spools to a temporary file and
  copies only after successful finish.
- **Native apps.** UIKit `MADocument` performs strict verified reads and refuses
  legacy caches; `verifyResult:queryIdentifier:parameters:error:` runs before
  print/export. macOS Viewer keeps a reviewed generation snapshot, pins and
  re-verifies before reviewed export. Windows Viewer uses `serve` over stdio.
  Native UI error/printing paths were source-audited only in R1.0B, not
  runtime-exercised (UI-095, UI-104).
- **`serve`.** `mad serve` keeps a reviewed manifest and durable pins across
  competing publications, tracks generations this session actually verified
  (`verifiedGenerationTokens`) and publication times, distinguishes session
  previews and legacy stable-map results, and fails closed on unverified modern
  results. Metadata surfaces (`inspect`, `result --summary`, `serve node-result`)
  emit the additive verification object
  `{"structure": "...", "rows": "read|not-read", "content": "not-checked"}`;
  `content` is always `not-checked` because no receipt v1/v2 field binds rows.
  Node selection validates every receipt node at root load (fail-closed
  publication unit); a reviewed valid node can be exported independently.
- **Root/node and MADQL ownership.** A classic composed refresh stages one
  generation per leaf/composing node and one root generation; retained files are
  named by each node's UUID; the receipt records `nodes` keyed by the query
  identifier string. A MADQL refresh executes one program and publishes the
  single root generation through the same transaction (`installingNodeResults:nil`).
  Parameterized documents publish receipt v2 with keyed value fingerprints;
  unparameterized documents publish v1.
- **Time-of-check limits today.** Verification (receipt/map/existence/schema/
  count) happens at selection; rows are read afterwards through SQLite with no
  content re-check. R1.0 C6-03b showed post-pin same-count mutation of reviewed
  generation A followed by `serve export` returning `1249.00` with exit 0.

---

## 2. Receipt v3 specification (proposal awaiting approval)

### 2.1 Version boundary and compatibility

- **New version, no mutation of v1/v2.** Version 3 is a new strict top-level
  schema. v1 and v2 remain readable under their existing rules (metadata
  identity, schema/count/cell validation, `content: not-checked`); they are
  **no longer emitted** by a v3 writer. `version` values other than 1, 2, 3 are
  refused as unsupported; no dual emission or in-place upgrade is introduced.
- **Older readers.** An existing build that reads a v3 receipt refuses
  `version: 3` with its unsupported-version error (`E_GENERATION`, "refresh it
  under this build"). That is expected for a pre-1.0 cache; this specification
  does **not** authorize changing already-shipped builds, and a refresh under
  an older build would overwrite the cache with a v1/v2 publication. New builds
  should tell the user the publication was created by a newer MAD build.
- **New reader, old receipts.** A v3-capable reader keeps v1/v2 read support
  with the existing structural/schema/count checks and reports
  `content: "not-checked"` (no content binding exists). It must never
  reinterpret a v1/v2 receipt as v3 or silently treat v3-required evidence as
  absent.
- **Publication marker in the column map (v3 only).** Proposed: the stable and
  retained column maps of a v3 publication carry a top-level plist key
  `madPublication` = `{"version": 3, "generation": "<generation of the entry the map describes>"}`
  (root generation for the stable map and root retained map; node generation
  for each node retained map; binary plist; older readers ignore unknown
  top-level keys). If a receipt is missing
  but the stable map carries `madPublication`, the cache is an incomplete modern
  publication (fail closed as `invalid`), not legacy. This prevents accidental
  receipt/marker/retained-file stripping from silently downgrading a v3
  publication to legacy. If the map key is also stripped, the remaining stable
  map and row file are indistinguishable from genuine legacy storage (§6); the
  design does not claim otherwise.
- **Required capabilities.** A v3 receipt lists tokens a reader must support:
  baseline `["content-integrity-sha-256", "row-storage-mad-sqlite-result-v1"]`
  (sorted). Unknown token → unsupported refusal before reading any referenced
  files. Capability tokens let future additions (for example a new storage
  version or canonical logical digest) be refused cleanly instead of
  misinterpreted.

### 2.2 Canonical serialization and strict parsing

- JSON: UTF-8, no BOM, object keys sorted lexicographically (UTF-8 byte order),
  no insignificant whitespace, integers as integral JSON number tokens (no
  exponent, fraction or leading zeros), strings JSON-escaped, trailing newline.
  v3 writers emit this canonical form. Readers validate **semantics**
  independently of key order/whitespace, but reject duplicate keys, non-integer
  number tokens, trailing garbage and invalid UTF-8 (a lightweight pre-scan
  analogous to R1.0B's integral-token check).
- Exact field sets per object; unknown or missing fields are invalid (or
  unsupported when a known future version/capability is named). No optional
  fields other than `parameter` (present iff parameterized) and per-column
  `scale` (present iff authoritative). Hexadecimal digests are lowercase
  64-character strings. `generation` is a canonical UUID string; `rowFile` and
  `columnMapFile` must equal `<generation>.maddb` / `<generation>.mdcache` with
  safe file names. `publishedAt` is an ISO-8601 UTC timestamp
  (`YYYY-MM-DDTHH:MM:SSZ`), informational; it is not an integrity input.
- No receipt self-digest is added: every semantic field is cross-checked
  against the document definition, the hash-bound column map, the row file or
  the SQLite contents; corruption of the timestamp alone has no integrity
  meaning.

### 2.3 Top-level fields

| Field | Type | Required | Meaning and validation |
|---|---|---|---|
| `version` | integer `3` | Yes | Receipt schema version. Other values unsupported/invalid per §2.1. |
| `publication` | object `{"state":"committed"}` | Yes | Explicit publication completion record. Written only after row files and maps are finalized and flushed. Any other state or missing field → incomplete/invalid receipt; never accepted as a verified publication. |
| `generation` | UUID string | Yes | Root generation token; names root row/map files; unique among root and node generations. |
| `publishedAt` | ISO-8601 UTC string | Yes | Time the publication committed; informational/display only; not an integrity input. |
| `definitionSha256` | 64-hex lowercase | Yes | SHA-256 of the `.mad` file bytes; must equal the current document's bytes (same `E_STALE` rule as today). |
| `parameter` | object `{declarationDigest, valueFingerprint}` | Present iff document declares parameters; forbidden otherwise | Same values/semantics as v2: `declarationDigest` is 64-hex SHA-256 of canonical declaration rows; `valueFingerprint` is exactly `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64hex>","digest":"<64hex>"}`. Missing/mismatched key, keyId, scheme or algorithm fails closed. Plaintext values never appear. |
| `rowStorage` | object `{"format":"mad-sqlite-result","version":1}` | Yes | Physical storage-layout identifier and version for root and node row databases. Version 1 is the published SQLite row format validated by R1.0B (ordinary rowid table `t<tag>`, physical columns in order, declared-type and cell storage-class rules). A reader refuses an unknown format/version as unsupported. Future typed storage publishes a new version/capability without changing the identity model (§8). |
| `requiredCapabilities` | sorted array of unique strings | Yes | Must include `content-integrity-sha-256` and `row-storage-mad-sqlite-result-v1`; any unsupported token → unsupported refusal before file reads. |
| `integrityAlgorithm` | string `"sha-256"` | Yes | Algorithm identifier for all per-entry digests in this receipt. Must be consistent with the capability token; other values unsupported. |
| `sources` | array of endpoint objects | Yes (may be empty) | Same strict schema as v1/v2 (`driver`, optional `host`/`port`/`database`/`instance`); informational source binding, no credentials. |
| Root result entry | fields below at top level: `rowFile`, `columnMapFile`, `rowCount`, `columns`, `integrity` | Yes | Root generation is the result of the document's root query (`MADDocumentExecution` generation query identifier `0`). |
| `nodes` | object mapping canonical positive decimal query-identifier strings to node result entries | Yes (may be `{}`) | Each node entry contains exactly `generation`, `rowFile`, `columnMapFile`, `rowCount`, `columns`, `integrity`. Keys are canonical integers (`1`, `12`; no leading zeros), generations unique across root and nodes, and each node identifier must resolve in the document definition or validation fails closed (existing R1.0B rule). Root/node relationships and query identities are bound through `definitionSha256` plus these keys; no duplicate `queryIdentifier` field is added. |

Result-entry fields (root inline and each `nodes` value):

| Field | Type | Required | Validation |
|---|---|---|---|
| `generation` | UUID string | Yes | Canonical; names `rowFile`/`columnMapFile`; unique in receipt. |
| `rowFile` | string | Yes | Exactly `<generation>.maddb`; safe name; regular non-symlink file in the cache directory; no `-journal`/`-wal`/`-shm` sidecars; `rowFileBytes > 0` for v3 (a zero-row publication still writes a valid SQLite database with the result table — observed 16,384 bytes). |
| `columnMapFile` | string | Yes | Exactly `<generation>.mdcache`; safe name; readable binary plist; its digest/length must match `integrity`. |
| `rowCount` | non-negative integer | Yes | Must equal map `rowCounter` and observed `SELECT COUNT(*)`; never repaired silently. |
| `columns` | ordered array | Yes | Non-empty for non-zero rows; each entry described in §2.4; count/order/keys match map `columnKeys`/`columns` and SQLite table columns exactly. |
| `integrity` | object `{rowFileSha256, rowFileBytes, columnMapSha256, columnMapBytes}` | Yes | `rowFileSha256`/`columnMapSha256` 64-hex lowercase; byte lengths non-negative integers equal to the actual file sizes (v3: row bytes > 0; map bytes > 0). Digests are SHA-256 over the **finalized exact file bytes**, not over a re-serialization. Both are verified before the entry is used. |

### 2.4 Ordered columns

`columns` is ordered and defines logical column identity. Each entry has an
exact field set:

| Field | Type | Required | Validation |
|---|---|---|---|
| `key` | non-empty string | Yes | Logical column identifier; unique within the entry; equals the column map entry's `identifier`; array order equals map `columnKeys` order and physical SQLite column order. |
| `type` | string | Yes | Existing `MADDataType` token (for example `MADDataTypeDecimal`, `MADDataTypeInteger`, `MADDataTypeString`); must be a known logical type, equal the map logical type, compatible with the declared SQLite type and query-scoped document schema (R1.0B rules). |
| `encoding` | string | Yes | Existing semantic encoding token (`number`, `decimal-string`, `boolean`, `base64`, `string`); must equal the deterministic encoding for `type`. Kept as the declared logical encoding contract. |
| `scale` | integer `1..38` | Present only when authoritative | For `Decimal`/`Number` columns only, equal to the published column map's positive `dataPercision` and (when the producing query's document schema declares positive `decimals`) equal to that declared scale. Omitted when the recorded scale is `0`/unspecified and when not a Decimal/Number column; absence means "no authoritative scale recorded" and is not a claim of zero scale. Existing undeclared-scale ambiguity remains DESIGN-008/DESIGN-014 scope. |

**Rationalization versus v1/v2.** v1/v2 `name` was written as a copy of `key`
and is omitted in v3 (display captions remain in the hash-bound column map).
`encoding` is derived from `type` but retained because it is the declared
logical encoding contract and an independent producer-consistency cross-check.

**Deferred fields.** `precision` and `nullable` are **not emitted** in v3.0.
The current column model has no authoritative precision contract (`dataLength`
is a provider width/length, not precision) and no authoritative nullability
(document schema fields carry `decimals` and `width` only; map `isNotNull` is
not enforced and SQL NULL is valid for every logical type). Adding either field
requires the DESIGN-008/3E.3C field-type contract, a new capability token and a
defined receipt-schema extension/version (§8). The v3 receipt does not pretend
to guarantee precision or nullability.

### 2.5 Validation order, failure behavior and unknown fields

A v3 reader validates in this order and fails closed at the first category:

1. **Envelope:** strict JSON parse (duplicate keys, integer tokens, UTF-8),
   field sets, value types/ranges/formats, `version`, `requiredCapabilities`,
   `integrityAlgorithm`, `rowStorage`. Malformed → invalid metadata
   (`E_GENERATION`); unknown version/capability/algorithm/storage → unsupported
   (`E_GENERATION`, actionable message); never a legacy fallback.
2. **Document and parameter binding:** `definitionSha256` matches the current
   `.mad` bytes (`E_STALE`), parameter declarations/fingerprint match effective
   values (missing key/keyId/value mismatch fails closed), node identifiers
   resolve in the definition, root/node generations unique.
3. **File identity and bytes:** expected file names exist as regular files in
   the cache directory; no sidecars; exact byte lengths match
   `rowFileBytes`/`columnMapBytes`; SHA-256 of the exact retained map bytes
   matches `columnMapSha256`; SHA-256 of the exact row file bytes matches
   `rowFileSha256`. Mismatch is a confirmed integrity failure (content
   verification failed); missing/wrong-type/sidecar is structural/invalid.
   Receipt integrity objects are validated before parsing the map or opening
   the row file with SQLite, so damaged bytes are not interpreted as a
   verified result.
4. **Map agreement and structure:** parse the hash-verified map; require the
   `madPublication` marker for v3 (`version:3`, matching the entry's generation); validate
   ordered `columnKeys`, columns, rowCounter, `urlFastCache`; require
   `rowStorage` v1 schema rules (ordinary rowid table, columns/order/declared
   types, no generated/hidden/column aliases, cell classes); require observed
   row count equals `rowCount`. Zero-row results use the same table/schema
   checks.
5. **Consumption:** rows are decoded through the existing error-aware decoder
   with query-scoped document type/scale cross-checks; a failed row read is
   `E_OUTPUT` and never becomes NULL or partial success.

**Failure categories** (machine tokens are a proposal pending the DESIGN-014
error-contract decision; existing CLI codes/exit statuses are preserved unless
the owner approves additions): `malformed_receipt`, `inconsistent_metadata`,
`incomplete_publication`, `unsupported_publication`,
`content_digest_mismatch`, `structural_damage`, `unverified_legacy`,
`cancelled`. All refuse the affected result without substitution, refresh,
credential acquisition or destination change. Diagnostics name the receipt
field/entry/file role, generation token and reason; they never include row
values, parameter values or credentials.

### 2.6 Illustrative receipts (synthetic)

All identifiers, digests and values below are synthetic placeholders; real
digests are lowercase 64-hex and computed over actual file bytes.

**A. Ordinary report (12 rows, Decimal amount with authoritative scale 2).**
The map `columnKeys` are `c…` physical keys and are bound by the map digest; the
receipt lists logical identifiers in projection order.

```json
{
  "columnMapFile": "7C0F4A1B-2D3E-4F50-8A61-92B3C4D5E6F7.mdcache",
  "columns": [
    {"encoding": "number", "key": "\"ledger0\".\"entry_id\"", "type": "MADDataTypeInteger"},
    {"encoding": "string", "key": "\"ledger0\".\"region\"", "type": "MADDataTypeString"},
    {"encoding": "decimal-string", "key": "\"ledger0\".\"amount\"", "scale": 2, "type": "MADDataTypeDecimal"},
    {"encoding": "string", "key": "\"ledger0\".\"note\"", "type": "MADDataTypeString"}
  ],
  "definitionSha256": "10e5c1e5e4a4c5a3d2b1908f7766554433221100ffeeddccbbaa998877665544",
  "generation": "7C0F4A1B-2D3E-4F50-8A61-92B3C4D5E6F7",
  "integrity": {
    "columnMapBytes": 1510,
    "columnMapSha256": "2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a",
    "rowFileBytes": 73728,
    "rowFileSha256": "c4be0773f4dd8dc4b2c2c4a30ae9b47c50b4810169634abfc45a4f04ff8e3f54"
  },
  "integrityAlgorithm": "sha-256",
  "nodes": {},
  "publication": {"state": "committed"},
  "publishedAt": "2026-12-27T00:00:00Z",
  "requiredCapabilities": ["content-integrity-sha-256", "row-storage-mad-sqlite-result-v1"],
  "rowCount": 12,
  "rowFile": "7C0F4A1B-2D3E-4F50-8A61-92B3C4D5E6F7.maddb",
  "rowStorage": {"format": "mad-sqlite-result", "version": 1},
  "sources": [{"database": "ledger.sqlite3", "driver": "sqlite3"}],
  "version": 3
}
```

Note: for an unparameterized document the `parameter` key is **absent** (not
`null`); the exact field set is enforced. The receipt above therefore omits
`"parameter"` entirely.

**B. Parameterized report (receipt v3 with keyed parameter identity).**
Same as A plus:

```json
"parameter": {
  "declarationDigest": "3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b",
  "valueFingerprint": {
    "algorithm": "hmac-sha256",
    "digest": "4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c",
    "keyId": "5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d",
    "scheme": "MAD-PARAM-VALUES-V1"
  }
}
```

The HMAC key stays in `.publication-param.key`; no plaintext parameter values
are stored. The parameter fields are validated only when the document declares
parameters; an unparameterized document with a `parameter` object is invalid.

**C. Composed report with multiple nodes.** Root plus two nodes keyed by their
positive query-identifier strings; each entry has its own generation token,
files, row count, ordered columns and integrity digests. The entries below are
truncated for illustration (full column arrays required):

```json
{
  "columnMapFile": "11111111-1111-4111-8111-111111111111.mdcache",
  "columns": [
    {"encoding": "number", "key": "\"orders0\".\"id\"", "type": "MADDataTypeInteger"},
    {"encoding": "decimal-string", "key": "\"orders0\".\"amount\"", "scale": 2, "type": "MADDataTypeDecimal"}
  ],
  "definitionSha256": "66554433221100ffeeddccbbaa99887766554433221100ffeeddccbbaa998877",
  "generation": "11111111-1111-4111-8111-111111111111",
  "integrity": {
    "columnMapBytes": 1120,
    "columnMapSha256": "6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e6e",
    "rowFileBytes": 20480,
    "rowFileSha256": "7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f"
  },
  "integrityAlgorithm": "sha-256",
  "nodes": {
    "12": {
      "columnMapFile": "22222222-2222-4222-8222-222222222222.mdcache",
      "columns": [
        {"encoding": "number", "key": "\"amounts0\".\"id\"", "type": "MADDataTypeInteger"},
        {"encoding": "decimal-string", "key": "\"amounts0\".\"amount\"", "scale": 2, "type": "MADDataTypeDecimal"}
      ],
      "generation": "22222222-2222-4222-8222-222222222222",
      "integrity": {
        "columnMapBytes": 980,
        "columnMapSha256": "8080808080808080808080808080808080808080808080808080808080808080",
        "rowFileBytes": 16384,
        "rowFileSha256": "9191919191919191919191919191919191919191919191919191919191919191"
      },
      "rowCount": 120,
      "rowFile": "22222222-2222-4222-8222-222222222222.maddb"
    },
    "13": {
      "columnMapFile": "33333333-3333-4333-8333-333333333333.mdcache",
      "columns": [
        {"encoding": "number", "key": "\"inventory0\".\"sku_id\"", "type": "MADDataTypeInteger"},
        {"encoding": "number", "key": "\"inventory0\".\"qty\"", "type": "MADDataTypeInteger"}
      ],
      "generation": "33333333-3333-4333-8333-333333333333",
      "integrity": {
        "columnMapBytes": 860,
        "columnMapSha256": "a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2",
        "rowFileBytes": 8192,
        "rowFileSha256": "b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3"
      },
      "rowCount": 60,
      "rowFile": "33333333-3333-4333-8333-333333333333.maddb"
    }
  },
  "publication": {"state": "committed"},
  "publishedAt": "2026-12-27T00:00:00Z",
  "requiredCapabilities": ["content-integrity-sha-256", "row-storage-mad-sqlite-result-v1"],
  "rowCount": 120,
  "rowFile": "11111111-1111-4111-8111-111111111111.maddb",
  "rowStorage": {"format": "mad-sqlite-result", "version": 1},
  "sources": [],
  "version": 3
}
```

**D. Zero-row result.** `rowCount: 0`; the row file is a valid finalized SQLite
database with the empty result table (observed 16,384 bytes at page size 8192),
so `rowFileBytes > 0` and the digest binds it like any other generation:

```json
{
  "columnMapFile": "44444444-4444-4444-8444-444444444444.mdcache",
  "columns": [
    {"encoding": "decimal-string", "key": "\"ledger0\".\"amount\"", "scale": 2, "type": "MADDataTypeDecimal"},
    {"encoding": "number", "key": "\"ledger0\".\"entry_id\"", "type": "MADDataTypeInteger"}
  ],
  "definitionSha256": "99887766554433221100ffeeddccbbaa99887766554433221100ffeeddccbbaa",
  "generation": "44444444-4444-4444-8444-444444444444",
  "integrity": {
    "columnMapBytes": 1024,
    "columnMapSha256": "c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4",
    "rowFileBytes": 16384,
    "rowFileSha256": "d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5d5"
  },
  "integrityAlgorithm": "sha-256",
  "nodes": {},
  "publication": {"state": "committed"},
  "publishedAt": "2026-12-27T00:00:00Z",
  "requiredCapabilities": ["content-integrity-sha-256", "row-storage-mad-sqlite-result-v1"],
  "rowCount": 0,
  "rowFile": "44444444-4444-4444-8444-444444444444.maddb",
  "rowStorage": {"format": "mad-sqlite-result", "version": 1},
  "sources": [],
  "version": 3
}
```

A historical v1 zero-row publication with a zero-length row file remains
readable only under the v1 rules; v3 does not admit zero-length row files.

### 2.7 Publication completion and finalization requirements (proposal)

For v3 publications the publication transaction must establish:

1. All writers are finished: the row file has been committed and closed; any
   read-write-capable connection on the staged file is closed (or never opened)
   before digesting. Indexes are created only before row insertion.
2. Retained map plist (with `madPublication` marker) and row files are fsynced.
3. Whole-file SHA-256 and exact byte lengths are computed with a streaming,
   bounded-buffer, cancellable digest over the finalized files, while holding
   the publication lock and with no other writer able to modify the files.
4. The receipt is validated (including digests/lengths and `publication.state:
   "committed"`), written atomically and fsynced with its parent directory.
   **The atomic replacement of `generation.json` is the v3 commit point.**
5. The stable map (with marker) is atomically replaced and fsynced; then the
   format marker is written `committed`; then prune runs.
6. On failure before step 4, snapshots restore the previous publication and
   remove attempted generation files. On failure after step 4, attempt the same
   restoration; if restoration fails, report the committed generation
   accurately. A process crash after step 4 leaves a complete committed v3
   receipt; the stable map may still name the previous generation, which is
   retained because prune has not run. A crash before step 4 leaves the
   previous receipt/stable map coherent (subject to the existing marker
   pending rules).
7. v3 readers do not rely on the legacy marker state when a valid v3 receipt
   exists, but a marker claiming a modern committed publication without a
   receipt (or a stable map marker without a receipt) is incomplete/invalid,
   never legacy.

This ordering changes only the v3 commit sequence. Existing v1/v2 writers are
not changed; a new v3 build emits v3 only.

---

## 3. Content-binding alternatives (evaluation and recommendation)

Criteria are evaluated for the accidental-corruption/consistency objective
(owner direction D3). Authenticity against a party that can rewrite both data
and receipts is explicitly out of scope.

| Criterion | A. Whole-file SHA-256 (row file + retained map) | B. Canonical logical result digest | C. Segmented/chunk verification | D. Hybrid (whole-file + canonical/segment) |
|---|---|---|---|---|
| Correctness guarantees | Binds exact published bytes of every authoritative file for one generation; detects every byte change present at verification time, including same-count/swaps/offsetting changes, truncation/extension, unused-page damage, header/schema changes, cross-generation substitution | Binds logical schema/values/order if the canonical encoding contract is correct; ignores physical-only bytes; catches logical mutations | Chunk-level (raw bytes) verifies only accessed chunks; row-segment level needs canonical row encoding to define boundaries | Union of A and B/C; still TOCTOU after last check |
| Detectable corruption classes | All byte-level corruption and substitution under accidental model; does not prove semantic/calculation correctness | Logical value/type/order/null changes; may miss corruption in unused pages/headers that doesn't alter logical rows; canonicalization ambiguity can mask differences | Only damage within verified chunks/segments until others are verified; a lazy "verified" state is partial by construction | All classes if all segments verified; partial state otherwise |
| Immutable publication requirements | Same as today: finalized files, no post-publication writers, sidecar-free read-only access | Same, plus canonical decoder must match writer's semantics exactly; future storage/type changes require re-canonicalization rules | Same, plus segment/chunk metadata must be bound and immutable | Same |
| Future typed storage (DESIGN-008 / 3E.3C) | Independent: digest covers bytes; new physical storage version/capability changes `rowStorage` only | Directly coupled: temporal kinds, decimal text, precision/scale, nullability, Unicode and order rules must be fixed first; storage redesign likely invalidates/replaces canonical format | Row segments coupled to canonical encoding; raw chunks independent but not row-aware | Most coupled and most work to evolve |
| Implementation complexity | Low: one streaming SHA-256 over each file + length; receipt adds four fields per entry; reuse existing validation layers | High: canonical type/schema encoding, exact decimals, temporals, NULL vs empty, Unicode, row order, collation-independent; new writer/reader/verification paths and versioning | Medium-high: chunk table or per-row segments; SQLite page reads must be tied to verified chunks (custom VFS/pread interception or verified copy) to make partial verification sound; canonical row segments if row-aware | Highest: both contracts and a partial-verification state machine |
| Portability | SHA-256 identical everywhere; platform backends verified equal on identical files (macOS/Linux/Windows) | Depends entirely on canonical implementation matching across platforms/locales | Same as A for raw chunks; canonical segments same as B | Same as union |
| Memory usage | Streaming buffer: measured bounded (~2.5 MB native process, ~6.8 MB ObjC runtime; no growth with file size). Existing `MADPublicationFileSHA256` loads whole file into `NSData` — must not be used for row files | Streaming possible, but decoder allocates values/text; more transient memory | Chunk buffer bounded; segment metadata table in receipt/sidecar | Bounded if streaming; segment table overhead |
| Publication overhead (measured, 331,603 rows) | 6.7 ms native (Apple/Linux M4-class), 49 ms portable Release-optimized M4, 69 ms Windows BCrypt, 295 ms Linux product `-O0`, 1.3 s Windows product `-O0` — vs refresh 1.1 s macOS (native ~0.6%, portable optimized ~4.4%) | Not implemented for measurement; prototype 92 ms native/703 ms Python on 20.4 MB (historical R1.0, different build) | Build cost like B for row segments; chunk table like A for raw chunks | A + B/C costs |
| Interactive first-read latency (measured) | 331k/20.4 MB: +6.7 ms native (first page 27.1 ms baseline → ~1.25×; portable 48.9 ms → ~1.8×). 100 MiB: 36 ms macOS/Linux M4, 358 ms Windows; 1 GiB: 370 ms macOS, 343 ms Linux, 3.7 s Windows (CPU lacks SHA extensions) | 20.4 MB: ~92 ms native prototype (historical; 3.4× slower than whole-file native); scales with rows/values | Raw 1 MiB chunk verify ~0.2–2 ms; row-segment canonical verify ~9 ms Python prototype for 4,096 rows (historical); requires authoritative page/segment mapping | Segment verify plus whole-file policy |
| Complete export overhead | One sequential full read+hash: 331k 6.7 ms native vs cached CSV export 3,779 ms (<0.2%); 100 MiB/1 GiB hash 36/370 ms macOS vs scan 22/202 ms; Windows 358/3703 ms vs scan 134/1179 ms | Full canonical pass per export (historically 92–703 ms for 20.4 MB) | Full export must verify all segments/chunks or whole file | Sum of checks |
| Random-access behavior | First access pays full verification once; afterward existing SQLite limited read (~0.07–2.2 ms warm) and in-session verified reuse | Full canonical pass before first page unless segmented | Best theoretical first-page latency if only needed segments/chunks verified, at cost of partial verified state and interception | Configurable |
| Cancellation | Chunked buffer loop checks cancellation between 1 MiB steps; no output/destination change on cancel | Decoder loop can check cancellation per row (slower granularity) | Per chunk/segment checks | Same |
| Recovery | Mismatch/error → refuse affected result, preserve destination/document/other generations; explicit refresh republishes; no automatic repair | Same, but canonical implementation bugs can create false matches or failures | Partial verified state must be discarded on any identity/selection change; recovery same | Same |
| Maintainability | Small, testable, independent of field semantics; one digest primitive and strict receipt schema | Large surface tied to unsettled DESIGN-008 and every type/collation change | Extra subsystem (segment tables, page mapping, partial state) with subtle correctness | Highest; duplicates contracts |
| Existing dependency availability | SHA-256 available in MADSHA256 (portable) and already-present platform libraries: Apple CommonCrypto (system), OpenSSL (Linux CMake `REQUIRED`; Windows static `libcrypto.lib` already linked), Windows CNG BCrypt (system; `bcrypt.h` already used) | Needs canonical encoder/decoder engineering (no existing contract) | Needs same + SQLite read interception/VFS work (none exists) | Needs both |
| Measured result / recommendation | **Recommended.** Simplest correct binding for accidental storage integrity; supports current and future typed storage without waiting for DESIGN-008 | **Rejected for initial implementation.** Adds semantic complexity/cost and depends on unresolved field-type contract; does not detect byte-level corruption that leaves logical rows unchanged; whole-file already detects every logical change because it changes bytes | **Rejected for initial implementation.** Lazy partial verification conflicts with a clear "verified before consumption" contract and needs read interception to be sound; measured whole-file cost with an accelerated backend is acceptable for current result sizes; revisit only under an explicit latency budget | **Rejected.** Union of costs and complexity without added detection for the stated threat model |

### Recommendation (Engineering Director recommendation)

Use **A: whole-file SHA-256 over the finalized row database and retained column
map**, stored in receipt v3, layered on the existing metadata, structural,
schema/count and cell-validation checks. This is the simplest correct binding
under the owner-approved D3 objective and the Engineering Director's preliminary
preference, and the measurements support it **with an accelerated SHA-256
backend**:

- On Apple M4 (CommonCrypto) and Linux on the same hardware (OpenSSL) a
  1 GiB file verifies in ~0.35–0.37 s warm-cache; 100 MiB in ~34–36 ms; the
  331,603-row ledger in ~6.7 ms.
- On the Intel Xeon E5-2630 v4 Windows workstation (no SHA extensions), 1 GiB
  costs ~3.7 s with BCrypt (3.2–3.3 s with OpenSSL) and 100 MiB ~0.36 s;
  interactive first-open latency for very large results on such hardware is a
  real trade-off to accept or revisit. In-session verified reuse and explicit
  per-operation re-verification boundaries keep navigation from paying it
  repeatedly.
- The portable `MADSHA256` is correct but depends on build optimization:
  measured ~415 MB/s on M4 `-O2`/`-Os` (49 ms for 20.4 MB, 2.6 s for 1 GiB),
  ~306 MB/s in the Linux container `-O2`, and ~70–166 MB/s at `-O0` (the Linux
  build script/CI and Windows engine build currently compile framework sources
  at `-O0`: 295 ms / 1.3 s for 20.4 MB and 15.7 s / 68.6 s for 1 GiB). Portable
  hashing alone is not acceptable for large results on unoptimized builds.
- Recommended implementation stance: a small streaming shared digest interface
  with platform-accelerated backends (CommonCrypto; OpenSSL where already
  required/linked; Windows CNG BCrypt or OpenSSL static) and `MADSHA256` as the
  portable fallback for unsupported/test builds. No new third-party dependency
  is introduced; however linking/using these existing libraries from the
  shared foundation is a build/dependency-stance decision for the owner
  (DESIGN-014/D8). Digests are byte-identical across backends (verified on the
  real small/331k fixtures across macOS/Linux/Windows).
- `MADPublicationFileSHA256` currently loads the whole file into `NSData`; R1.0D
  must add a streaming helper (bounded buffer, cancellation) and must not use
  the whole-file helper for row databases.

This recommendation does not claim protection against a coherent rewrite of
both files and receipt (authenticity), against modification after the
verification boundary, or against incorrect provider acquisition/calculation.

---

## 4. Bounded performance experiments (experimental observations)

Full raw samples: private evidence `measurements/*.json`; curated tables in the
PR performance artifact. Synthetic fixtures and the synthetic B4 ledger only.

### 4.1 Environments

| Environment | Identity | Notes |
|---|---|---|
| macOS | Apple M4, 16 GB, macOS 26.7.4 (arm64) | Prototypes compiled `-O2` for native; `MADSHA256` measured `-O2`/`-Os` (matching Release-optimized framework) and `-O0` for comparison. |
| Linux container | `mad-linux:phase-b` Docker image, arm64 Linux 7.0.14-linuxkit, 6 CPUs, 7 GB RAM, container-local overlay storage (not a host bind mount for fixtures) | Runs on the same M4 host under Docker Desktop virtualisation; OpenSSL EVP native; GNUstep `MADSHA256` compiled with exact GNUstep flags at `-O2` and at product flags (`-O0`; no `-O` in `gnustep-config --objc-flags`, `CMAKE_BUILD_TYPE=Debug`). |
| Windows | Windows 11 Enterprise Evaluation, Intel Xeon E5-2630 v4 @ 2.20 GHz (Broadwell; no SHA-NI), 100 GB class RAM, local disk | Native prototypes compiled Clang 20.1.8 `-O2` (BCrypt CNG; OpenSSL static comparison) and `MADSHA256` `-O2` plus product flags `-O0` (Windows engine build currently passes `-g -O0` and `-DDEBUG=1`). |

### 4.2 Fixtures

| Fixture | Bytes | Notes |
|---|---:|---|
| `small.maddb` | 73,728 | Real publication of the 1,000-row synthetic ledger via the current production-code CLI; page size 8192, 9 pages, header 1/1, no sidecars |
| `ledger331k.maddb` | 20,430,848 | Real publication of the 331,603-row synthetic B4 ledger; 8 columns including `TEXT MAD_DECIMAL(18,4)`; page size 8192, 2494 pages, `quick_check=ok` |
| `synthetic_100mib.maddb` | 104,939,520 | Generated on each platform with the same Python script/schema (8 columns, ~1 KiB note, 89,538 rows, 8192-byte pages); bytes differ by platform SQLite version, same size/schema |
| `synthetic_1gib.maddb` | 1,074,446,336 | Same generator, 916,937 rows; 1 GiB class |

The real `small` and `ledger331k` files are byte-identical across the three
platforms and all backends produced the same SHA-256 values
(`c4be0773…e3f54` and `d55f7a84…0880b`).

### 4.3 SHA-256 streaming results (warm page cache; medians; ranges in raw JSON)

| Size | macOS CommonCrypto | macOS MADSHA256 `-O2`/`-Os` | Linux OpenSSL EVP | Linux MADSHA256 `-O2` / product `-O0` | Windows BCrypt CNG | Windows MADSHA256 `-O2` / product `-O0` |
|---|---:|---:|---:|---:|---:|---:|
| 73,728 B | 0.03 ms | 0.18 ms | 0.03 ms | 0.26 / 1.03 ms | 0.37 ms | 1.33 / 4.78 ms |
| 20.4 MB (331k) | 6.71 ms (3.0 GB/s) | 48.9 ms (418 MB/s) | 6.63 ms (3.1 GB/s) | 65.8 / 294.6 ms | 69.3 ms (295 MB/s) | 122.9 / 1,298 ms |
| ≈100 MiB | 36.1 ms (2.9 GB/s) | 250.7 ms (418 MB/s) | 33.6 ms (3.1 GB/s) | 340.3 / 1,516 ms | 357.5 ms (293 MB/s) | 626.5 / 6,645 ms |
| ≈1 GiB | 370.1 ms (2.9 GB/s) | 2,591 ms (415 MB/s) | 343.4 ms (3.1 GB/s) | 3,512 / 15,661 ms | 3,703 ms (290 MB/s) | 6,490 / 68,603 ms |

- Peak RSS for the streaming native probe was ~2.5 MB on macOS/Windows (the
  Linux probe reported a constant 12,764 KB including its loaded shared
  libraries; constant with file size). MADSHA256 harness RSS was ~5.9–6.8 MB
  on macOS, ~21 MB on Linux GNUstep, ~15–17 MB on Windows GNUstep; constant
  across sizes (runtime baseline, not file size).
- Windows OpenSSL static comparison: 69–81 ms for 20.4 MB and 3.19–3.35 s for
  1 GiB (slightly faster than BCrypt; both software on this CPU).
- Raw sequential read (no hash, warm): 20.4 MB <1 ms on macOS/Linux, 6.6 ms
  Windows; 1 GiB 53 ms macOS, 27 ms Linux, 344 ms Windows. Bounded per-file
  cache-bypassed passes: macOS `F_NOCACHE` 1 GiB hash 616 ms / read 281 ms,
  100 MiB hash 84 ms / read 47 ms; Linux `posix_fadvise(DONTNEED)` 1 GiB hash
  734 ms / read 101 ms, 100 MiB hash 75 ms / read 10 ms (the Linux result may
  not fully drop overlay/page cache; treat as a best-effort hint, not a cold
  storage guarantee). Windows cold-cache was not measured (no safe supported
  non-privileged per-file drop was used; system-wide purge prohibited).
- **Historical discrepancy disclosed:** R1.0 reported portable `MADSHA256`
  ~75 MB/s (273 ms/20.4 MB) with NSInputStream/NSData. Re-running the R1.0
  `mad_sha_bench` reproduced ~270 ms, and our `MADSHA256` `-O0` build reproduced
  ~268–291 ms, while `-O1`/`-O2`/`-O3`/`-Os` builds measure ~48–49 ms. The
  historical number therefore reflects an unoptimized build or I/O wrapper; it
  is not the inherent speed of the implementation. Apple Release builds are
  optimized; Linux CI/build-script and Windows engine builds currently use
  `-O0`, where the slow throughput is real.

### 4.4 Existing operations and first-open/export implications

- **321k ledger CLI baseline (macOS Release, current production code; binary
  built at `6194f8655` identical production tree to `bef96a590`):** `inspect`
  34.3 ms, `result --summary` 26.6 ms, first page (`--limit 20`) 27.1 ms, late
  page 30.4 ms, cached CSV export 3,778.6 ms (output size recorded in raw JSON);
  row file SHA-256 unchanged, zero sidecars, same file set after reads/exports.
  Adding whole-file verification: native +6.7 ms (~+25% first page / ~+0.2% CSV
  export); portable optimized +48.9 ms (~+180% first page); portable `-O0`
  +295 ms. Actual refresh of the same fixture: 1.1 s (hash +0.6% native, +4.4%
  portable optimized).
- **Read-only SQLite metadata/limited/scan/quick (medians):**

| Operation | macOS small / 331k / 100 MiB / 1 GiB | Linux container | Windows |
|---|---|---|---|
| Open + pragmas + `SELECT COUNT(*)` (`meta`) | 0.08 / 2.99 / 13.35 / 125.0 ms | 0.06 / 1.43 / 5.86 / 54.9 ms | 1.40 / 17.2 / 76.7 / 699.5 ms |
| First 20 rows (`limited`) | 0.07 / 0.07 / 0.10 / 0.73 ms | 0.05 / 0.06 / 0.09 / 0.13 ms | 0.53 / 1.23 / 0.55 / 2.24 ms |
| Read-only full table scan (`scan`) | 0.17 / 39.0 / 22.5 / 201.9 ms | 0.14 / 32.7 / 15.0 / 150.5 ms | 1.86 / 97.4 / 133.9 / 1,178.5 ms |
| `PRAGMA quick_check` | 0.12 / 18.7 / 27.6 / 305.4 ms | 0.11 / 16.9 / 18.2 / 189.0 ms | 0.74 / 58.1 / 150.9 / 1,639.8 ms |

- **First-open vs export.** On Apple/Linux M4-class hardware, whole-file native
  verification at 1 GiB (~0.37 s) is comparable to the existing open-time count
  scan (~55–125 ms) and to a single table scan (~150–202 ms); it is negligible
  next to a real CSV export (3.8 s for 20 MB). On the Windows Broadwell
  workstation, 1 GiB verification (~3.7 s) dominates a first-page read (~2 ms)
  and exceeds a table scan (~1.2 s); 100 MiB adds ~0.36 s. This is the main
  latency trade-off; it does not change publication cost materially.
- **Repeated open.** With an explicit in-session verification record (generation
  + digest + file identity), repeated navigation/paging reuses the verified
  state and pays a file-identity stat (historical R1.0 stat ~0.004–0.007 ms)
  plus existing metadata/row reads; a new process (each CLI invocation) pays
  the full verification again under the proposed policy. No cross-process cache
  is proposed.

### 4.5 Measurement limitations

Warm-cache medians are not cold-storage guarantees; no system-wide cache purge
was performed; Linux Docker shares the M4 host and results are environment-
specific; Windows lacks hardware SHA extensions so its SHA throughput is much
lower than Apple/Linux; synthetic 100 MiB/1 GiB files have wider rows than the
B4 ledger and were generated per platform (bytes differ); no integrated CLI
first-open/export was built for 100 MiB/1 GiB — those are component measurements
and sums; `sqlite_meta`/`scan` used a C harness against the platform SQLite
macOS system SQLite 3.51.0 / container system libsqlite3 / Windows bundled SQLite 3.53.x; memory is process peak
RSS including runtime baselines.

---

## 5. Verification policy and result lifecycle (proposal awaiting approval)

### 5.1 Verification layers and states

Four layers are distinguished everywhere:

1. **Metadata validation** — receipt schema/version/capabilities, definition
   fingerprint, parameter identity, root/node identity and relationships, column
   declaration agreement with the hash-verified map. No row file access needed.
2. **Structural validation** — file presence/regularity/names/sidecar absence,
   exact byte lengths, map/row digests (content layer actually follows), SQLite
   header/page-size/page-count/file-size agreement, ordinary-rowid table and
   columns/declared types, observed count, zero-length rules.
3. **Content verification** — streaming SHA-256 of the exact finalized row file
   and retained map bytes against receipt v3; confirmed byte-level integrity.
4. **Row interpretation** — error-aware SQLite cell decoding, storage-class and
   UTF-8 checks, query-scoped document type/scale cross-checks; a failed read
   refuses; it never silently yields NULL/partial output.

Verification states (per result entry, per process/session epoch):

| State | Meaning | Allowed operations |
|---|---|---|
| `unbound` | v1/v2, legacy stable-map, or session result: no content digest exists | Existing structural/schema behavior; content labelled `not-checked`; legacy/session policy per §6 |
| `unverified` | v3 receipt metadata/structural checks passed, content digest not yet checked (or invalidated) | No row presentation/export as verified; metadata may report `content: not-checked` / pending |
| `verifying` | Streaming digest in progress | Cancellable; no output |
| `verified` | Receipt, map and row digests/lengths matched, structure valid, identity snapshot current | Rows/exports allowed under the verification policy |
| `failed` | Confirmed mismatch, structural damage or unreadable state | Refuse affected entry; withdraw displayed result; no substitution |
| `unsupported` | Receipt version/capability/storage/algorithm not supported by this build | Refuse; no legacy fallback; suggest newer build or explicit refresh |
| `cancelled` | User/operation cancelled during verification | No output; state discarded; retry allowed |

**State transitions:** `unbound → unbound` (until explicit refresh creates new
generation; no in-place upgrade); `unverified → verifying → verified` (digest
match, identity snapshot recorded); `unverified → verifying → failed` (mismatch,
I/O error, structure failure); `unverified → verifying → cancelled → unverified`;
`verified → unverified` on file identity change, generation change, receipt
replacement for selection, explicit re-verify, or process exit (re-verify if a
new operation requires it); any state `→ unsupported` for a newer incompatible
publication; `failed` and `unsupported` are terminal for that entry/selection
until an explicit new selection/refresh/retry establishes a new epoch.
`verified` does not survive a recorded identity change.

### 5.2 Shared verified-reader contract

Every consumer uses one shared engine contract (no per-interface validators):

1. **Select under the publication lock:** read/validate receipt; resolve the
   requested root/node entry; acquire durable pins for the generations it will
   read (and, if the policy is whole-publication, all entries); capture the
   validated manifest entry, expected digests/lengths and file paths. Release
   the lock before long hashing so publication/prune critical sections are not
   held for seconds; the pin prevents prune from deleting the generation.
2. **Metadata validation** of the manifest/entry and definition/parameters.
3. **Structural pre-check** (regular file, no sidecars, byte lengths) then
   **streaming content verification** over the pinned, finalized bytes with a
   bounded buffer and cancellation polling (digest before SQLite interprets the
   bytes). Compare lengths and SHA-256 for the row file and retained map.
   Re-stat the paths/descriptors after verification and bind the verification
   record to: cache namespace, generation token, entry role, receipt/
   `definitionSha256`, `rowFileSha256`/`columnMapSha256`, file identity
   (size, device/file ID, inode, mtime/ctime) captured immediately before and
   after the digest pass, and algorithm.
4. **Map/schema/count validation** and installation using the hash-verified map
   and existing R1.0A/R1.0B checks.
5. **Consumption:** keep the pin; re-check file identity at each new operation
   boundary; re-verify content when the record is absent, invalidated by
   identity change, from another process or process restart, or when the
   operation policy requires a fresh check (exports/reviewed exports/print).
   The verification record is reused only within one process/session while all
   reuse conditions hold. A pin does not establish content identity.

**Guarantees and limits:** content verification establishes that the bytes
matched the published digest at the verification boundary. It does not prove
authenticity (a coherent rewrite of files and receipt is outside D3), provider
or calculation correctness, or immutability after the boundary. On POSIX an
already-open read-only descriptor keeps the old inode across rename-based
replacement (so replacement after open does not alter rows read from that
descriptor), but an in-place write to the same inode is visible to any open
descriptor until an identity change or a fresh digest catches it. On Windows,
open-handle/share semantics differ; retention of the SQLite read handle and
identity checks behave per platform. A same-size same-identity in-place write
between verification and reads is the residual TOCTOU window; re-verifying at
full-consumption/export/print boundaries narrows it, and a full per-read copy/
VFS is not proposed (measured cost/complexity not justified for D3).

### 5.3 When validation occurs, by operation

| Operation | Metadata / structure | Content verification | Rows / output | Notes |
|---|---|---|---|---|
| `inspect` | Yes | Not by default; reports `content: not-checked` unless a current verification record already exists for the same process/identity | No row read | Availability/count only after structural/schema checks; never claims content verified without performing it |
| `result --summary` / `serve` summary | Yes | Same as inspect | No row read | `rows: not-read` |
| `result` first/limited/random-access page | Yes | Whole entry verified before first output (or reuse a current in-session verified record) | Rows after verification | Entry-scoped for root/node unless whole-publication policy chosen (§5.4) |
| Full enumeration / `result` all rows | Yes | Whole entry verified; fresh verification at operation start for a new process/operation | Streaming rows | No partial output on failure |
| Cached CSV/JSON/standard/exact exports | Yes | Fresh whole-entry verification at export start; destination staging preserved | Staged output replaces destination only after complete success | Re-verify even if the session previously verified the generation (detects post-pin same-size mutations; C6-03b) |
| HTML/PDF/json-report rendered exports | Yes | Fresh whole-entry verification before rendering; renderer row source uses verified rows | Same staging | Layout reuse never authorizes unverified rows (§7) |
| Native viewing (open/selection) | Yes | Whole entry verified before first page is presented; cancellable; UI remains usable | Pages after verification; in-session navigation reuses record with identity check | On failure withdraw/clear affected display and offer recovery (§9); do not display known-invalid rows |
| Native printing | Yes | Fresh verification before print job/render begins | Print output | UIKit direct-print spool limitation UI-095 remains; verification before starting avoids most late failures |
| `serve` node-result (summary) | Yes | Not by default (`content: not-checked`) | No rows | Provenance labels as today |
| `serve` node-result (rows/paged) | Yes | First row request verifies; subsequent paged requests in the same session reuse the record with identity re-check (or fresh verify per owner policy) | Rows | Fresh verify on full-row request/export |
| `serve` reviewed generation export | Yes | Fresh whole-entry verification for the requested reviewed generation under the reviewed manifest/pins | Export output | No substitution; same-size post-pin mutation detected; destination preserved |
| CLI `--generation` / reviewed generation | Yes | Fresh whole-entry verification of the requested generation when present in the verified manifest/retained receipt | Rows/export | Refusal when no longer retained; no fallback |
| Composed root/node selection | Yes | Requested entry verified; node entries verified when selected (or all on whole-publication policy) | Requested entries | Root data does not read node files at consumption time; see §5.4 |
| Legacy/session result access | Existing structural checks | No content binding exists (`unbound`); never claim `verified` content | Per approved legacy policy (§6) | Explicit label/opt-in pending owner D5 |

### 5.4 Composition, root/node and publication-unit semantics

Receipt v3 binds every entry independently. **Recommendation:** validate
metadata/relationships for the whole receipt, verify content per selected
entry, and report/verify node entries when they are selected; reviewed
generation export verifies every entry it exports. This keeps a healthy root
readable when an unrelated node file is damaged and avoids hashing all nodes on
every root open. **Alternative:** retain the current fail-closed
whole-publication unit (verify every entry on any selection); simpler
invariant, higher latency for multi-node results. This root-vs-node invalidation
semantics decision remains DESIGN-014 scope; either policy is compatible with
the receipt schema and shared reader contract.

### 5.5 Identity changes, concurrency, interruption and destination safety

- **Concurrent publication** never mutates a published generation; it writes
  new UUID files and atomically replaces the receipt/stable map. A reader that
  selected/pinned A continues to read A while B publishes and prune protects A.
  A reader that has not selected re-reads the current receipt under the lock.
- **Replacement after selection:** rename-based replacement makes a path resolve
  to a different inode; the identity check detects it before the next operation
  boundary (an already-open POSIX descriptor remains on the old inode). The
  reader re-verifies or refuses; it never silently switches to the new content.
- **Post-pin in-place mutation:** detection requires a verification boundary;
  export/reviewed export/native print/printing and full reads perform fresh
  verification under the approved policy; ordinary in-session page navigation
  does not re-hash the whole file on every page (performance) and relies on the
  recorded identity check plus the residual TOCTOU limit. The verifier never
  returns rows when a fresh check fails.
- **Changes during enumeration:** output is staged and atomically committed
  only after complete success; a detected identity change or SQLite read error
  aborts the operation, removes staging and preserves the previous destination.
  An undetected same-identity in-place change during a single read is the
  documented residual limit; re-stat after enumeration detects replacement and
  logs/refuses before destination replacement where the policy requires it.
- **Cancellation:** verification polls the operation's cancellation token
  between bounded 1 MiB reads; cancellation stops the digest without touching
  files, discards partial verification state, cleans staging and preserves the
  destination and previous generation. CLI signal handling keeps its existing
  exit/cancel behavior.
- **Process interruption:** verification is read-only and holds no persistent
  state; a killed process leaves the existing durable pins/staging rules
  unchanged. No temporary copy or verification sidecar is created.
- **Repeated reads:** reuse only under §5.2 conditions; never share verified
  state across processes without re-verification; identity-only checks are not
  content identity (they trigger re-verification or refusal, never promotion to
  verified from `unverified`).
- **Offline:** all verification is local reads of receipt/map/row files; no
  provider connection, credential lookup, implicit refresh or automatic
  repair. A failure offers explicit refresh guidance only.

---

## 6. Historical and legacy result policy (proposal; owner direction D2/D5 pending)

Owner-approved D2: preserve existing historical offline results where
practical; avoid silent reinterpretation/destruction; defer the formal
compatibility baseline; no designated baseline; no new legacy readers or
migration infrastructure authorized by this design. Owner-approved D3: the
guarantee covers accidental corruption, incomplete operations, unintended
modifications, metadata inconsistencies and generation substitution, not
authenticity.

| Cache state | Evidence present | Treatment (proposal) | May rows be consumed automatically? |
|---|---|---|---|
| Receipt v3 | Valid v3 receipt + bound files | Verify metadata, structure and content per §5; `content: verified` only after digest match | Yes, as verified when checks pass; refusal on failure |
| Receipt v2 (parameterized) or v1 | Valid v1/v2 receipt | Existing identity/parameter/schema/count/cell validation; `content: not-checked` (no content binding); never presented as content-verified | Yes under current behavior with explicit content `not-checked`; historical result preserved; explicit refresh creates v3 |
| Genuine pre-receipt legacy cache | Stable map + row file only; no receipt, no marker, no retained modern map, no `madPublication` map marker | Explicit `structure: legacy` / unverified; read-only offline; never claims verified content | **Recommendation:** metadata/inspect allowed with label; full data/export/print requires explicit opt-in (or refusal in verified contexts) per approved D5 policy; no automatic consumption; no deletion; explicit user refresh creates a new verified generation |
| Stripped v3 modern publication | Receipt/marker/retained files removed, but stable map carries `madPublication` marker | `invalid` — incomplete modern publication; never legacy | No |
| Partially removed modern publication | Marker `committed` without receipt; retained map/row without receipt; retained map missing/damaged; row missing while receipt names it | `invalid` / integrity failure; actionable refresh; previous healthy generation preserved if available for explicit selection | No |
| Incomplete v3 publication | `publication.state` missing/not `committed`; missing required fields/digests/lengths; digest mismatch; sidecars present; missing/invalid map marker | `invalid`/failed; never legacy; no substitution | No |
| Newer unsupported implementation | Receipt version > 3; unknown required capability; unknown `rowStorage` format/version; unknown algorithm; unknown column type token | `unsupported` (`E_GENERATION`); never legacy fallback; message advises a newer MAD build or explicit refresh; no automatic refresh/network | No |
| Stripped everything (v1/v2 or v3) | Receipt, marker, retained files, telemetry and any `madPublication` map marker all removed; only a stable map + row file remain | **Indistinguishable from genuine legacy storage** — the file formats are identical; no technical test can establish prior modernity. Treated by the legacy row above; this residual ambiguity is recorded as BUG-079 and the limitation is stated wherever legacy status is reported | Per legacy opt-in policy; never labelled verified |

**Explicit opt-in versus automatic consumption (recommendation for D5):**

- **Read-only inspection** of historical/legacy results remains available
  offline and is always labelled `legacy` / `content: not-checked` in machine
  and human output.
- **Explicit opt-in** (a user-selected command/flag or UI confirmation
  negotiated by capability) is required before exporting, printing or
  presenting legacy rows as data rather than as an unverified preview; the
  output/response carries the unverified label. Refusal is the default in
  verified contexts (reviewed generation export, automated interfaces without
  the opt-in capability).
- **Automatic consumption** (scripts, background export, Windows Viewer via
  `serve`) must not treat legacy data as verified; automation can inspect the
  structured `verification` object. No silent network reconnection, refresh or
  credential acquisition occurs; refresh is always an explicit user action that
  creates a new verified generation and never rewrites history in place.
- **Preservation:** never automatically delete legacy/historical results or a
  failed publication's files; keep the existing prune protections (pins,
  previous generation). The future compatibility baseline remains DESIGN-015;
  user-managed snapshots remain DESIGN-016.

---

## 7. Derived-layout identity (BUG-080 design response; proposal)

### 7.1 Current identity inputs and gap

`MADReportFormatter -layoutDependencyDigest` (`MADReportFormatter.m`) hashes a
`MAD-LAYOUT-DEPENDENCY-V1` record containing: engine revision, platform, OS
version, locale identifier, document filename/path, override identifier, render
query/document-model/root-query/default-database/default-query identifiers,
database class, render result generation identifier and row count, ordered
result column keys plus identifier/fieldName/type/nativeType/scale/length,
formatter options, page/paper/margins geometry, and the canonical effective
definition digest (store graph including unsaved edits). Derived stores are
`<legacyIdentifier>_v2_<identityDigest>.madac` with `MADPG001` validated page
records, a manifest/coverage check on open, per-page checksum validation on
access, transactional publication (`completed=1` only at commit) and one
offline rebuild from pinned rows on corruption.

The identity includes the generation token and row count, **not** authoritative
content identity. A healthy layout cache built for generation A remains
identity-valid after A's row file is modified in place; the renderer reuses the
layout while reading the damaged rows and exports corrupted values (C5-05).

### 7.2 Proposed response

1. **Verified authoritative reads are the primary control.** Rendering,
   printing and export obtain rows through the shared verified-reader contract
   (§5); a healthy derived layout never authorizes consumption of unverified or
   corrupted rows. If content verification fails, rendering fails with the
   confirmed-integrity error (D1): no partial output, destination preserved,
   displayed result withdrawn, existing recovery actions offered.
2. **Bind derived-layout identity to authoritative content.** Introduce a new
   domain version `MAD-LAYOUT-DEPENDENCY-V2` (old v1 identities are not reused;
   derived caches are disposable and rebuilt). Add to the digest:
   - the authoritative integrity class and binding: for v3, the root entry's
     `rowFileSha256`, `rowFileBytes`, `columnMapSha256`, `columnMapBytes` and
     receipt version; for v1/v2/session/legacy, an explicit `unbound` marker
     plus existing generation token/row count (never silently treated as v3
     content identity);
   - effective definition digest remains included (including unsaved edits);
   - existing schema/geometry/locale/platform/engine/render-node inputs remain.
   The column map digest subsumes several individual schema fields but those
   are cheap and retained as defense against producer inconsistency.
3. **Invalidation:** identity mismatch, changed content digest/receipt version,
   changed definition/layout/schema/platform/locale/geometry/engine, a
   transition to failed/cancelled verification, or corrupted/missing derived
   records → discard only that identity's derived `.madac` namespace (and its
   SQLite sidecars) and rebuild once from verified rows; second failure returns
   the existing `MADReportRenderErrorDerivedLayoutCorrupt` and preserves the
   destination. Layout stores never touch `.maddb`/receipt/map files.
4. **Partial builds, cancellation and recovery:** the existing one-transaction
   publication and `completed=1` manifest rule remain; the build reads only
   verified rows; if verification fails or is cancelled during a build, the
   derived transaction rolls back, the partial store is not committed, and the
   operation fails without altering authoritative files or the destination. A
   later explicit render verifies again and may rebuild. Existing decoded-page
   LRU limits remain unchanged; v2 layout identity may change on any
   authoritative content change, which conservatively discards reusable layout
   (acceptable: correct over stale, and content changes only through explicit
   refresh or corruption).

Implementation belongs to R1.0D (BUG-080); this section is a proposal and does
not modify `MAD_LAYOUT_CACHE.md`'s implemented record except to point here.

---

## 8. Relationship to future field-type architecture (DESIGN-008 / 3E.3C)

Layers are kept separate:

| Layer | Owner / contract | R1.0C position |
|---|---|---|
| Logical field semantics (kinds, decimal exactness, temporal kinds/precision/range/zone, nullability, binary, Unicode) | DESIGN-008 / 3E.3C (pending) | Not decided here |
| Provider-specific mapping (driver metadata, declared types, offsets, unsigned/currency edges) | Drivers / DESIGN-008 | Not changed here |
| Physical SQLite representation (table/column naming, declared type, collation/functions, value encodings) | `rowStorage` v1 (R1.0B) | Recorded as format/version; future v2 versioned by capability |
| Publication serialization and identity (receipt) | This document (proposed) | v3 identity + byte-bound content; column contract limited to authoritative current facts |
| Verified consumption (whole-file digest, metadata/structure/schema/cell checks) | This document / shared reader | Independent of logical type redesign |
| Presentation/formatting (locale, patterns, exact JSON tokens) | Reporting/export contracts, DESIGN-008 #4/#5 | Unchanged |

**Stabilized before the field-type redesign:**

- Byte-bound content integrity (row + map) and generation/definition/parameter
  binding; receipt version boundary; strict parsing/unknown-capability refusal;
  root/node entry structure; `rowStorage` format/version + capability token;
  ordered column `key`/`type`/`encoding`; optional authoritative `scale`; row
  count/count enforcement; failure/unverified policy hooks.

**Explicitly versioned/deferred to DESIGN-008/3E.3C:**

- Logical temporal kinds and precision/range metadata, exact decimal precision
  alongside scale, authoritative nullability, provider-specific type
  attributes, canonical logical row encoding/digest (option B), and any
  physical SQLite representation change.
- A future physical storage `mad-sqlite-result` version 2 (for example typed
  temporal columns or changed decimal encoding) publishes new
  `rowStorage.version`/capability tokens; v3 receipts remain structurally
  valid, old readers refuse unsupported storage versions, and historical v3
  receipts stay byte-verifiable under their recorded storage version while a
  reader supports that version. If new per-column fields (precision,
  nullability, logical kind) are added, they require a defined receipt schema
  extension/version (v4 or capability-gated column contract) — v3 readers must
  refuse rather than guess.
- No canonical semantic digest is designed now; if later needed for
  cross-generation logical identity or external interoperability, it is an
  optional additional capability, not a replacement for byte binding.

**Decisions that must precede R1.0D** are the owner decisions in §11;
DESIGN-008 itself does not need to be fully resolved for R1.0D because
whole-file byte binding and the existing logical type tokens do not depend on
it.

---

## 9. Graceful failure and user experience (D1 implementation requirements)

Owner-approved D1: confirmed invalid data must fail safely, the application
must remain usable, affected displayed results are withdrawn, healthy unrelated
documents/operations are preserved, the report definition and user edits are
preserved, the failure is explained actionably with recovery options, offline
operations never reconnect, generations are never silently substituted, export
destinations are preserved, evidence is preserved and disposable derived caches
are rebuilt only from healthy results.

**Required behavior once R1.0D implements detection:**

- **Stop affected consumption:** any confirmed integrity failure refuses rows,
  previews, exports and printing for the affected result entry; no known-invalid
  rows are presented as trusted values. Already-displayed affected results are
  cleared/withdrawn and labelled invalid; healthy root/nodes or unrelated
  documents remain usable (subject to the composition policy decision).
- **Preserve:** document definition and unsaved edits; previous healthy
  generations; existing export destinations (staging atomic replacement); raw
  evidence (files untouched; no automatic deletion); recovery options.
- **Do not:** silently substitute another generation, automatically refresh or
  reconnect, contact credentials/providers during offline verification, or
  reinterpret legacy data as verified.
- **Recovery actions:** explain which result/file failed and why in
  understandable language; offer explicit Refresh (user-initiated, creates a
  new generation; never automatic), return to design, select another healthy
  generation/node where available (explicit, labelled), copy diagnostic
  details without secrets, close the affected report, or for legacy results
  follow the approved opt-in/refusal policy (§6).
- **Native apps (required future interface work, not implemented here):**
  iOS/macOS/Windows withdraw the affected rendered result/preview, disable
  export/print for it, surface an error banner/dialog with the actions above,
  preserve the PDF/print state policy (clear previews; remove partial PDFs;
  record print errors; UI-095 direct-print spool limitation remains), and keep
  the app responsive during verification (progress/cancel). Windows Viewer
  obtains the state through `serve` errors/verification objects. Native UI
  paths were source-audited only in R1.0B; implementing them requires
  platform runtime tests.
- **Machines:** CLI uses existing error envelope/exit statuses (`E_GENERATION`
  exit 4 for receipt/content/structural integrity refusals; `E_OUTPUT` exit 5
  for row read/interpretation failures) unless the owner approves an additive
  integrity code; `serve` returns structured errors and the additive
  verification object, keeps the session operational, and never returns
  success with `structure:"invalid"` data. `inspect`/`result --summary` remain
  metadata-only and are honest about `content: "not-checked"`. Verification
  object extension proposal: `content` becomes `verified|not-checked`
  (successful outputs) with failures expressed as refused errors carrying a
  category token; a new capability token is advertised by v3-capable builds.
- **Diagnostics:** operation-boundary logs record initiation, outcome and
  failure category (generation token, entry role, file role) without row
  values, parameter values or secrets; no logging in hash/row hot loops
  (`mad-logging`).
- **UI coverage:** `UI_COVERAGE.md` UI-104 is updated for the proposed
  content-state/opt-in requirements and a new proposed row (UI-114) records
  the future content-integrity state and confirmed-corruption recovery
  workflows across engine/CLI/`serve`/native viewers. Recording them
  authorizes nothing.

---

## 10. Implementation roadmap and acceptance criteria (proposal)

### 10.1 Stages and PR boundaries

**R1.0D — Publication content integrity implementation** (after owner approval
of §2, §3, §5, §6 policy and §7):

| PR | Scope | Main files (expected) | Exit criteria |
|---|---|---|---|
| D1 | Shared streaming SHA-256 digest interface with platform backends (CommonCrypto; OpenSSL on Linux/Windows if approved; Windows CNG; `MADSHA256` fallback), bounded buffer, cancellation, test vectors/equivalence, benchmark record; no format change | `MADFoundation` (new/updated digest source/header), Linux/Windows source inventories, unit tests | Identical digests across macOS/Linux/Windows for vectors and real fixtures; bounded RSS; cancellation; existing builds/tests green |
| D2 | Receipt v3 writer/validator/reader; finalization close-all-writers + digest computation under publication lock; v3 commit ordering; `madPublication` map marker; strict canonical JSON; v1/v2 read compatibility unchanged; unsupported/malformed/incomplete refusal; zero-row/parameterized/composed receipts; receipt/schema/commit fault-injection tests | `MADPublicationReceipt.{h,m}`, `MADPublication.m`, `MADDataTableFast.m` (finalization), `MADDataTable.m` (map marker), CLI/serve receipt read paths, tests | v3 receipts validate; same-count/byte mutations refused; v1/v2 still read; rollback/committed-state semantics; no unrelated register/doc regressions |
| D3 | Shared verified-reader contract: lock/pin capture then streaming verification outside lock; identity snapshot/reuse/invalidation; per-operation policy; per-entry composition policy per owner decision; legacy/unverified policy per owner decision; error categories/diagnostics; capability/verification object; destination preservation/cancellation; renderer row source uses verified rows | `MADDocumentExecution`, `MADReportExportSource`, CLI/serve selection/export/print paths, native engine adapters, tests/CLI process suite | Every §10.2 acceptance category passes on macOS/Linux/Windows headless suites and compiled CLI; offline/legacy/destination tests pass; performance recorded against baselines |
| D4 | Derived-layout identity v2 + verified render rows (BUG-080); invalidation/rebuild/cancellation; layout tests and BUG-080 regression | `MADReportFormatter`, `MADArrayCaching`/layout tests, `MAD_LAYOUT_CACHE.md` update | Healthy layout + damaged rows refuses; rebuilt layout matches; no content claims for unbound layout |
| D5 | Native app verification-state presentation and confirmed-invalid withdrawal/recovery wiring per UI coverage (may be scoped with D3 or a separate approved PR; broad native UI redesign not included) | `MADocument`, macOS/Windows/UIKit viewer/print/export paths, localized strings, platform tests | Platform runtime tests (not source-audit only) for failure/refusal/destination/document preservation; UI_COVERAGE updated |

**R1.0E — Pinned verification and bounded acceptance** (after R1.0D):

- Re-verification/identity policy at all consumption boundaries, including
  reviewed/pinned post-pin mutation (C6-03b), `serve` session reuse/export
  re-verification, native print/export; deterministic fault injection at
  verification/identity boundaries; port remaining DEBT-017 acceptance tests;
  cross-platform parity matrix; bounded memory/performance acceptance records
  on small/331k/100 MiB/1 GiB fixtures; durability/TOCTOU limitations recorded
  against DEBT-016; no expansion into formal verification.

**R1.1 — Independent numerical verification:** independent oracles (not MAD
code) for exact decimals, aggregates, types, temporals, grouping/order and
cross-provider values after storage integrity is established; separately
assigned.

**3E.3C — Field-type storage integration:** DESIGN-008 decisions; logical
kinds; physical storage v2/version/capabilities; optional new receipt column
contract/v4; migration/legacy labeling; preserve historical v3 receipts and
offline results.

Dependencies: R1.0D requires owner approval of receipt v3/algorithm and
backend stance, verification policy/budget, legacy policy and error/machine
contract; D1→D2→D3/D4; R1.0E requires D3/D4; R1.1 and 3E.3C remain separately
approved stages.

### 10.2 Objective acceptance tests

| Category | Required objective cases and assertions (headless CLI/engine on macOS/Linux/Windows plus native runtime where applicable) |
|---|---|
| Same-count value changes | Single-cell edits (text, integer, exact decimal text, NULL↔empty, Unicode, same-length and different-length), late-row change, group key change in disposable copies: v3 verification detects digest mismatch; every data consumer refuses with `E_GENERATION`/documented error; `inspect`/summary never report verified/available rows; destination sentinel and staging unchanged; legacy/v1/v2 behavior documented (`content: not-checked`) |
| Offsetting monetary mutations | Two-row +x/−x and swap amounts with unchanged grand/group totals: digest mismatch detected; refused everywhere; totals/CSV/JSON/HTML/PDF/report not emitted |
| Row swaps / substitutions | Swapped rows, replaced row with another valid value, duplicated row in one file: refused; digest differs |
| Cross-generation row replacement | Replace A's row file with B's valid row database of same/different size/count: A's digest/length/map binding fails; no fallback to B; B remains valid; destination preserved |
| Column-map replacement | Replace retained map with another generation's/synthetic map or alter scale/type/caption/column order: map digest mismatch or map/receipt cross-check refuses; stable-map marker mismatch for missing receipt refuses as incomplete modern |
| Post-pin mutations | Reviewed generation A pinned, B published, then A mutated same-count/same-size; reviewed export/node-result/print refuses; healthy B unaffected; no substitution; sentinel destination preserved; in-session reuse identity invalidation tested |
| Changes during reads | Deterministic hook mutating or replacing a file between verification and consumption / during enumeration: detectable identity changes trigger re-verification or refusal; staged output removed; destination preserved; documented residual same-identity TOCTOU limit has a characterization test |
| Derived-layout reuse | Healthy `.madac` with damaged rows: render/export refuses rather than using layout to present corrupted values; layout identity changes with content digest; damaged/deleted layout rebuilds once from verified rows with identical output; partial/cancelled build rolls back |
| Truncation and structural damage | Truncate at header/page/free-page boundaries, append bytes, zero-length, missing row/map, missing table/column, view/virtual/`WITHOUT ROWID`/generated/hidden/rowid-alias schema, sidecar presence: refused before availability/rows; no all-NULL success |
| Failed publication | Fault injection before/after marker/stable map/retained map/receipt/stable marker/prune: previous publication intact and readable until commit; failed commit restores or accurately reports committed state; attempted files cleaned; no v3 receipt with uncommitted files; destination preserved |
| Failed verification | Missing/damaged/wrong-length/wrong-digest files, I/O error, cancellation: no output, no substitution, previous healthy generation/document/edits/destination preserved; error actionable; explicit retry/refresh recovers; logs exclude data/secrets |
| Offline results | Cached v3/v1/v2/legacy reads and exports with provider unavailable: zero provider/credential events; verification local; no auto refresh/reconnect/repair; explicit refresh positive control |
| Legacy handling | Genuine legacy healthy/zero-row: labelled unverified/refused per approved policy on every surface; stripped v3 with map marker → invalid; stripped all modern evidence → indistinguishable documented; v1/v2 readable with `content: not-checked`; newer version/capability/storage → unsupported refusal, no legacy fallback; parameterized v2/v3 identity mismatch refused |
| Healthy cross-platform equivalence | Same fixtures/vectors produce identical SHA-256 and identical rows/exports on macOS/Linux/Windows; zero-row/all-NULL/Unicode/exact decimal/negative/empty values; performance/RSS recorded and bounded (streaming RSS does not grow with file size); no new machine-contract regressions for v1/v2 consumers |

### 10.3 Practical stopping point

R1.0 result-integrity work is complete for its approved scope when: receipt v3
and whole-file content verification are implemented and accepted across
macOS/Linux/Windows headless suites and compiled CLI; BUG-073, BUG-079 and
BUG-080 are resolved within the approved legacy/derived-layout policy; the
R1.0E pinned-verification acceptance tests pass; permanent acceptance tests
from DEBT-017 cover the §10.2 categories; and documentation/coverage are
updated. Further result-integrity expansion is not continuous feature work:

- **Stop here** for accidental storage integrity. R1.1 numerical verification
  and later correctness stages are separate correctness work, not more
  integrity machinery.
- **Deferred/separate proposals:** keyed authenticity if the threat model later
  includes malicious local rewriting (DESIGN-014); canonical logical digest
  only for a concrete interoperability/product need (3E.3C); user-managed
  historical snapshots (DESIGN-016); deeper crash/power-loss durability
  experiments (R1.3/DEBT-016) bounded as planned; segmented/lazy verification
  only if an owner-approved latency budget requires it for very large results.
- Do not expand into general formal verification, custom cryptography or
  speculative UI features.

---

## 11. Required owner decisions (recommendations, not approvals)

| # | Decision | Recommendation | Evidence / impact |
|---|---|---|---|
| 1 | Approve receipt v3 schema (§2) and whole-file SHA-256 binding of row file + retained map (option A) with strict version/capability boundaries and no v1/v2 emission | Approve as specified; v1/v2 remain readable with `content: not-checked`; v3 is the only emitted format | §2–§4; simplest correct D3 binding independent of DESIGN-008 |
| 2 | Approve SHA-256 backend/linkage stance: platform-accelerated streaming (CommonCrypto; OpenSSL already built on Linux/Windows; Windows CNG) with portable `MADSHA256` fallback | Approve accelerated backends; no new third-party dependency; keep fallback; update Linux/Windows build optimization only if portable fallback throughput matters | §3–§4 measurements (orders-of-magnitude difference; Windows/Linux product `-O0` portable throughput unusable at 1 GiB) |
| 3 | Approve verification timing/reuse policy: metadata-only surfaces `content: not-checked`; data operations verify before output; in-session verified reuse with identity check; fresh verification for exports/reviewed export/print; residual TOCTOU accepted; composition per-entry vs whole-publication policy | Approve per §5 with per-entry composition verification; accept residual TOCTOU limits; owner may set performance budgets later | §5; C6-03b; measurements |
| 4 | Approve legacy/unverified surface policy (D5): explicit label on inspect/summary, opt-in required for full legacy data/export/print, no legacy in verified contexts, v3 `madPublication` map marker, preserve/never auto-delete, no auto refresh | Approve recommendation in §6; implement labels and explicit opt-in; document indistinguishable stripped-all case | §6; BUG-079; D2 deferral keeps baseline open |
| 5 | Approve derived-layout identity v2 (content binding + verified render reads, BUG-080) and error/machine contracts (verification `content` vocabulary, capability token, refusal categories using existing CLI exit codes) | Approve §7/§9 proposals; keep additive/machine-compatible contracts; no broad GUI redesign in R1.0D beyond required withdrawal/error wiring | §7, §9; UI-104/UI-114 |

Each decision is an Engineering Director recommendation or proposal awaiting
owner approval; none is recorded as approved in the registers by this document.

---

## 12. Diagrams

GitHub-compatible Mermaid diagrams for the proposed architecture (structural
syntax reviewed; visual rendering is checked only where disclosed in the PR
evidence). The same diagrams are published in the PR architecture artifact.

### 12.1 Publication and finalization lifecycle (§1.2–§2.7)

```mermaid
flowchart TD
  A["Refresh acquires rows into a staged generation"] --> B["Staged row DB finalized: endBulkInsert commits and closes insert writer"]
  B --> C["Column map written, non-finite, row and map checks"]
  C --> D["Publication lock: definition fingerprint and commit validation"]
  D --> E["Marker pending written"]
  E --> F["Retained map marked madPublication and fsynced, row files fsynced"]
  F --> G["Close remaining writer-capable handles, stream SHA-256 and exact byte lengths for root and node row files and maps"]
  G --> H["Build and validate receipt v3"]
  H --> I["Atomic generation.json write, fsync, parent sync: v3 commit point"]
  I --> J["Stable column map replaced atomically and fsynced"]
  J --> K["Marker committed written"]
  K --> L["Install in memory and prune unreferenced generations under pins and leases"]
  F -.->|failure before commit| X["Restore snapshots and remove attempted generation files"]
  G -.->|failure before commit| X
  H -.->|failure before commit| X
  I -.->|failure after commit seal| Y["Attempt restore, if restore fails report the committed generation"]
```

### 12.2 Verification and reader ownership (§5.2)

```mermaid
flowchart LR
  S["Reader requests a root or node entry"] --> L["Acquire publication lock: validate receipt metadata, capture manifest entry, acquire durable pin"]
  L --> R["Release lock before long hashing"]
  R --> M["Metadata validation: version, capabilities, definitionSha256, parameter identity, node mapping"]
  M --> F["Structural checks: regular files, safe names, no sidecars, exact byte lengths"]
  F --> H["Streaming SHA-256 of row file and retained map over pinned bytes with cancellation polling"]
  H --> V{"Digest and length match"}
  V -->|no| X["Verification failed: refuse entry, withdraw display, preserve destination and document"]
  V -->|yes| I["Record verified state: generation, digests and file identity snapshot"]
  I --> P["Parse hash-verified map, validate schema, count and types"]
  P --> C["Rows accepted with existing error-aware cell decoding while the pin is held"]
  C --> U["In-session reuse with identity re-check, fresh verification for export, print and reviewed export"]
```

### 12.3 Failure and recovery paths (§9)

```mermaid
flowchart TD
  F["Confirmed integrity failure or structural or unsupported refusal"] --> A["Stop consumption of the affected result entry"]
  A --> B["Withdraw or clear the affected displayed result"]
  B --> C["Preserve document, unsaved edits, healthy generations and existing destinations"]
  C --> D["Show actionable error category without secrets or row content"]
  D --> E{"User chooses recovery"}
  E -->|Explicit refresh| R["User-initiated refresh creates a new generation, no automatic reconnect"]
  E -->|Return to design| G["Designer opens with definition and edits intact"]
  E -->|Select healthy generation or node| S["Explicit labelled selection, no silent substitution"]
  E -->|Close affected report| X["Close affected report, preserve evidence"]
  E -->|Legacy opt-in per approved policy| L["Read-only unverified access clearly labelled, never promoted to verified"]
```

### 12.4 Compatibility decisions (§6)

```mermaid
flowchart TD
  A["Read publication receipt"] --> B{"Receipt exists"}
  B -->|yes| C{"Version supported"}
  C -->|no| U["Unsupported: refuse, no legacy fallback, advise newer build or explicit refresh"]
  C -->|yes| D{"v3 or v1/v2"}
  D -->|v3| E["Validate v3 metadata, structure and content digest"]
  E -->|match| V["Verified content"]
  E -->|mismatch or incomplete| I["Invalid or integrity failure: refuse, never legacy"]
  D -->|v1/v2| F["Existing identity, schema and count validation, content not-checked"]
  B -->|no| G{"Committed or pending marker, retained modern map or v3 map marker"}
  G -->|yes| I
  G -->|no| H{"Stable map present"}
  H -->|no| N["Missing result"]
  H -->|yes| L["Legacy unverified: labelled, explicit opt-in or refusal per approved policy, indistinguishable when all modern markers are stripped"]
```

## 13. Non-authorization

This document records an architecture, specification and bounded research. It
does not authorize production source, test, persistent format, API, UI,
dependency, CI, script, AGENTS.md, skill or `TODO.md` changes, nor R1.0D/R1.0E
implementation, nor merging or opening issues for register entries. The
register entries recorded alongside it are findings and follow-ups, not
remediation instructions.
