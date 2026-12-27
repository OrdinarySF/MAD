# ARCHITECTURE.md

A short map of MAD's architecture and ownership boundaries. `AGENTS.md` is the
authoritative policy; `mad-architecture` and `mad-docs` carry the detailed workflow.
Consequential architectural decisions and their rationale are preserved as
[Architecture Decision Records](decisions/README.md); design documents remain
authoritative for exact contracts. Verify current source before relying on
implementation details.

## Product and platforms

MAD is an open relational reporting format and embeddable Objective-C/C engine: a
portable `.mad` document, materialized results, a parametric report layout and native
Designer/Viewer applications plus the shared `mad` CLI.

| Surface | Entry points | Role |
|---|---|---|
| iOS/iPadOS | `MADDesigner/` (UIKit), `MADExplorer/` | Designer, Viewer, file explorer; UIKit-only components stay in the app layer. |
| macOS | `Mac/` (AppKit, `NSDocument`), `CLI/` | Designer/Viewer, print/export and the native CLI over the shared engine. |
| Windows | `Windows/App/` (WPF), `Windows/Client/`, `Windows/Engine/` | Designer/Viewer and `.NET` client through the shared engine and `serve`; headless engine/CLI build with GNUstep/Clang. |
| Linux | `Linux/` Docker toolchain | Headless engine, tests and CLI compiled with pinned libobjc2/GNUstep and C dependencies. |

The shared engine is the canonical implementation of query execution, document
operations, publication, validation and rendering. Interfaces parse and present; they
do not fork semantics. `MAD` contains the report/query engine, `MADFoundation`/`MADAPI`
the core abstractions and database base, `MADSqlite3` the SQLite wrapper and materialized
store, `MADMySQL`/`MADTdsClient`/`MADPostgres` the live drivers, `MADBarcodes` barcode
elements, and the exporter registry the output formats. `Compressor/` builds pinned
static dependencies.

## Document, results and derived caches

- **`.mad` definition:** a bzip2 tar container with `StoreContent/store.sqlite`, a
  portable hand-written SQLite schema. It holds the report definition, layout and
  connection references, never credentials or materialized results. Opening, rendering
  or exporting does not modify it; explicit save uses safe replacement.
- **Verified result publication:** refresh acquires typed rows, then publishes a
  coherent generation (`generation.json`, row `.maddb`, column map `.mdcache`, receipts,
  publication lock and pins). Readers validate identity and generation coherence,
  tolerate interrupted refresh without exposing partial data, and supply pinned reads
  to exports. Offline reads never contact a provider or acquire credentials. A modern
  integrity failure never falls back to a legacy cache. R1.0A (merged PR #140 at
  `906a225be`) enforces physical row-file/count integrity and error propagation;
  R1.0B (merged in PR #141 at `bef96a590`) adds logical column-map,
  SQLite ordinary-rowid result-table/schema/declared-type, cell storage-class
  and query-scoped document type/scale validation plus additive verification
  state on metadata surfaces and actually-verified serve generation labels.
  Native UI paths were source-audited only.
  Identity/metadata validation does not yet bind row content (`BUG-073`,
  `BUG-079`, `BUG-080` remain open); the owner-approved failure behavior (D1),
  integrity objective (D3), pending verification decisions and the R1.0C
  proposed receipt v3/verified-consumption architecture (independent-review
  reconciliation revision 2: identity/context model, engine-owned verified-result
  contract, receipt commit authority, digest outside the publication lock,
  metadata integrity/associations, save/restamp semantics, explicit states and
  streaming guarantees, historical snapshot requirements and gated writer
  activation; not approved, not implemented) are recorded in
  `docs/project/design/MAD_RESULT_INTEGRITY.md`,
  `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`,
  `docs/project/design/MAD_RECEIPT_V3_SCHEMA.json` and `DESIGN-014`/`DESIGN-017`.
- **Derived layout cache:** `.madac` stores hold page membership (`reportIndexes`) and
  placement records (`reportLayout`) in a versioned SQLite namespace keyed by formatter
  identity, page size, generation and a canonical dependency digest (`MADReportFormatter`).
  `MADArrayCaching` stores validated compact `MADPG001` per-page records in SQLite with
  a byte-budgeted decoded-page LRU (64 KiB per cache default; 0 disables). Layout is
  disposable: a missing, stale or damaged generation is discarded and rebuilt once
  offline from verified rows, or rendering fails explicitly without partial output; it
  never triggers a provider refresh or falls back to a legacy archive. Dependency
  identity, validation, recovery and bounds are recorded in
  `docs/project/design/MAD_LAYOUT_CACHE.md` (DESIGN-013; BUG-065/BUG-066 fixed and
  merged in PR #133).
- **Scratch isolation and lifetime:** preview, export and print paths use operation-
  private scratch overrides rather than mutating shared cached layout. Temporary
  directories have an owner and cleanup path. Closing the document releases in-memory
  cache objects; verified rows survive process termination, while app caches remain
  purgeable platform storage. A second open can reuse published rows and layout when
  the generation and layout identity still match; CLI/export pagination is recomputed
  in scratch.

## Rendering and extension boundaries

Four extension seams keep format, provider, presentation and element specifics out of
common loops:

1. **Drivers** acquire typed values, schema, parameters, cancellation and provider
   errors into the shared data model.
2. **Exporters** write representations (JSON/JSON-report, HTML, PDF etc.) from the
   reviewed result and rendered page model through the exporter registry.
3. **Report elements** present individual content (labels, data fields, aggregates,
   barcodes, formulas) inside layout bands.
4. **Result views** present a selected result and respect its verified identity,
   pagination and mobile resource limits.

Layout and pagination preserve row order, section/group boundaries, exact decimal and
NULL semantics, locale/override formatting and explicit per-placement formatting.
Prepared field metadata is scoped to the render context, definition revision, result
generation, table/schema, query node and binding dependencies, so stale values cannot
leak across renders, undo/redo, offline reopen or overlapping builders.

## Capability route

| Topic | Where to start |
|---|---|
| Exact field types, decimal/temporal fidelity | `STATUS.md` candidates (3E.3C.2), `DESIGN_ISSUES.md` DESIGN-003/008, `.claude/skills/mad-types/SKILL.md`, `tests` in `MADFoundation`/`MADSqlite3`. |
| Driver fixes and provider semantics | `.claude/skills/mad-driver/SKILL.md`, framework suites and live test-lab guidance (`mad-test-lab`); keep provider SQL and native values in driver frameworks. |
| Independent invalidation, local regrouping | `STATUS.md` (3E.3D.1), DESIGN-011, `.claude/skills/mad-reporting/SKILL.md`, `.claude/skills/mad-cache/SKILL.md`; acquisition versus organization versus pagination versus appearance dependencies. |
| Sampled preview | `STATUS.md` (3E.3D.2); sample budgets and storage stay separate from verified results. |
| MADQL | `.claude/skills/mad-madql/SKILL.md`, `docs/developers/madql-spec.md`, DESIGN-011; save/emit/apply round trips and render grouping. |
| Expressions/formulas | `STATUS.md` (3E.3E), DESIGN-004/007, `.claude/skills/mad-report-element/SKILL.md`; bind once and evaluate in defined contexts. |
| Data grid | `STATUS.md` (3F), DESIGN-006; bounded views over a reviewed result, comparing sorting before indexes. |
| Derived layout cache and scheduling decisions | `docs/project/design/MAD_LAYOUT_CACHE.md` (merged PR #133, DESIGN-013), `DESIGN_ISSUES.md`, `mad-cache`/`mad-reporting`; scheduling changes remain subject to owner review. |
| Result integrity and receipt verification | `docs/project/design/MAD_RESULT_INTEGRITY.md` (D1–D4, R1.0A merge record, R1.0B merged validation architecture/matrix and limits, R1.0C status), `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` (R1.0C proposed receipt v3, content binding and verified consumption; not approved), `DESIGN_ISSUES.md` DESIGN-008/014/015/016/017, `BUGS.md` BUG-073/BUG-079/BUG-080/BUG-081/BUG-082/BUG-083/BUG-084, `BUGS_FIXED.md` BUG-074–BUG-078 (R1.0A/R1.0B), `TECHNICAL_DEBT.md` DEBT-016–DEBT-019, `UI_COVERAGE.md` UI-027/UI-104/UI-114/UI-115, `MADDataTable.m`, `MADDatabaseSqlite3.m`, `MADDataTableFast.m`, `MADDocumentExecution.m`, `MADCLIReportCommands.m`, `MADCLIServe.m`, `mad-cache`; verify current verification state from source before relying on it. |
| User-facing capability coverage and platform parity | `docs/project/registers/UI_COVERAGE.md`, `.claude/skills/mad-ui-coverage/SKILL.md`; composition authoring is implemented on macOS and Windows and absent on iOS (UI-040). |

## Interfaces and contracts

The CLI registry is authoritative for command discovery, arguments, machine contracts
and help; JSON/NDJSON/human output share validation, credentials, effects and operation
semantics. Diagnostics belong at operation boundaries, omit secrets and stay out of
hot loops. Public Objective-C boundaries state nullable/recoverable/programmer outcomes
per `docs/project/design/MAD_ERROR_AND_NULLABILITY.md`. Register findings and decisions
with `mad-engineering-review`; keep the approved queue in `TASKS.md` and never edit
`TODO.md`.
