# ADR-0004 — Private results by default, shared definitions, explicit distribution and separate execution/access context

- **Status:** Accepted — architectural direction; owner-private filesystem storage merged in PR #145 at `282a9b55e` (BUG-083 fixed); execution-context metadata model/validation implemented in R1.0D2A (in review); descriptor/key/import details proposed
- **Decision date:** Not recorded separately; direction recorded in the 2026-12-27 revision 3 specification and R1.0C review reconciliation
- **Recorded:** 2026-12-27
- **Owner / approval basis:** Owner product context and Engineering Director directions in `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §0.1, §2; implementation details remain proposed
- **Normative specification:** [`../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md) §1, §2, §5.3, §8.3; proposed schema [`MAD_RECEIPT_V3_SCHEMA.json`](../design/MAD_RECEIPT_V3_SCHEMA.json)
- **Related records:** `DESIGN-017`, `DESIGN-014`, `DESIGN-015`, `BUG-083`, `BUG-081`, `UI-104`, `UI-115`, PR #142, PR #143

## Problem and context

Report definitions are intended to be shared, while materialized results carry
business data whose access depends on the execution environment, principal,
source resolution and authorization context. Current cache namespaces are keyed
by document path; files were observed `0755`/`0644` under umask 022 (`BUG-083`);
parameters select input rows, not permission to access data. Two users (or two
database accounts, profiles or session overrides) opening the same document
with the same parameters must not implicitly share a result. A future
centralized processing service is desirable but its authorization and
distribution design is not authorized here.

## Decision

### Approved architectural direction

- Keep report definitions (`.mad`) shared as authors intend; materialized
  results are private to the execution context by default.
- Separate execution/access context from parameters and document identity.
  Parameters select inputs among rows the context is permitted to read; they
  never establish authorization or identity by themselves.
- Distribute results only through explicit share/export or future preserved
  historical snapshots; opening a shared cache directory is not an implicit
  sharing mechanism.
- Do not build a server, scheduler, tenant system or enterprise authorization
  infrastructure in this direction. Future centralized execution must define
  its own service-owned execution/result contract and scheme/capabilities.

### Proposed implementation details

- Owner-private managed result store: cache root/namespace directories mode
  `0700` (or per-user ACL equivalent on Windows), files `0600`, explicitly
  checked rather than relying on umask; shared/network roots that fail
  current-user ownership/permission checks cannot hold automatically consumable
  verified results.
- Receipt v3 carries `executionContext = {scheme:"MAD-EXECUTION-CONTEXT-V1",
  scope:"user-local", keyId, binding}`. The binding is an HMAC-SHA256 or
  equivalent keyed digest over a canonical local context descriptor (OS
  principal/profile, installation/host where cache may roam, effective source
  resolution/connection profile and authorization identity, trust/transport
  policy and overrides); local keys are owner-only and never portable. Key
  rotation/loss fails closed to `context_incompatible`.
- `sources` persists only a non-sensitive driver classification plus an opaque
  `MAD-SOURCE-IDENTITY-V1` HMAC identity bound to the context key. Raw
  hostnames, ports, database paths/names, instance names, account names,
  credentials and parameter values are never persisted in v3 receipts,
  filenames, diagnostics or logs.
- Automatic result reuse requires execution-definition, parameter and context
  compatibility; mismatch refuses rows/export/print as `context_incompatible`
  (or `unverified_historical` for explicit labelled historical recovery).
  Offline verification checks local bytes/associations, never queries provider
  permissions or reconnects.

### Implemented today

- Owner-private managed result storage (BUG-083, authorized implementation
  branch `fix/bug083-private-result-storage`, implementation/tests commit
  `54537b0f6`, independent-review correction commit `daf936e4b`, final
  targeted reconciliation commit `261b3829d`; merged in PR #145 at master
  `282a9b55e`, fixed record in `BUGS_FIXED.md`):
  `MADFoundation/Source/MADPrivateStorage.{h,m}` establishes and validates the
  filesystem privacy boundary for MAD-managed cache namespaces and artifacts
  (row databases, maps, receipts, markers, keys, telemetry, locks, pins/stage
  markers, scratch/session/workspace stores). POSIX/Apple directories are
  `0700` and files `0600` with Apple ACL inspection/removal of foreign ALLOW
  entries; Windows uses protected per-user DACLs plus SYSTEM/Administrators,
  refusing remote/non-ACL volumes; symlinks/reparse points, unexpected types,
  ownership mismatches and protected containers are refused; existing
  recognizable MAD namespaces are safely tightened without recursive migration
  or unrelated-file changes (Windows repair avoids tree-wide inheritance
  propagation so unrelated child ACLs stay untouched, while new children
  inherit the protected DACL). Explicit exports, report definitions, recovery
  and credential stores are unchanged. The independent-review correction adds
  active-SQLite-lifetime coordination (metadata-only validation and
  DatabaseInUse repair refusal for registered connections, never opening or
  closing active database/sidecar descriptors independently; registration now
  follows actual SQLite connection destruction so deferred closes with
  outstanding statements, BLOBs or backups keep registration and locks),
  separation of validation from provenance-gated repair, the owner-policy
  refusal of untrusted parameter keys without automatic tightening, child-first
  partial-repair sequencing with retry rescanning, and error-carrying failed
  `MADDataTableFast` enumerators that never reopen a prior cache URL. See
  `MAD_RESULT_INTEGRITY.md` and the private BUG-083 review for correction
  details and platform limits.
- Existing cache roots remain per OS user and namespaces still hash the
  canonical document path; v2 receipts record parameter declaration digest,
  keyed value fingerprint and source endpoint metadata, but no authorization
  context identity. Existing parameter identity prevents plaintext value
  persistence and detects value mismatch within the same cache key; it does not
  bind the execution account/profile/session.
- **R1.0D2A (2026-12-27, branch `feat/r10d2a-receipt-v3-metadata`,
  implementation commit `20d42fafe`, in review):** the immutable receipt v3
  metadata model represents `executionContext` (`MAD-EXECUTION-CONTEXT-V1`,
  `user-local`, `keyId`, `binding`) and opaque `MAD-SOURCE-IDENTITY-V1`
  sources; validation requires every `sources[].identity.keyId` to equal the
  receipt's own `executionContext.keyId` (`inconsistent_metadata` if
  contradictory) and compares coherent receipts against supplied current
  context keyId/binding (`context_incompatible` on mismatch). No local
  execution-context descriptor/key derivation, capture, explicit sharing/import
  contract or historical snapshot is implemented. `DESIGN-017` remains
  pending for descriptor/key/sharing decisions.

### Deferred or unresolved

- Exact local execution-context descriptor fields, key derivation/rotation,
  whether a non-secret display label is retained, explicit share/import UX and
  historical snapshot import semantics — tracked in `DESIGN-017` and
  `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §11 rows 5–6.
- Local filesystem privacy for the current OS user is implemented, but
  execution-context compatibility (database account/profile/session overrides)
  is not inferred from filesystem ownership and is not yet bound in receipts.
  Cross-user Windows runtime verification and ordinary non-elevated execution
  remain environment coverage limits recorded in the private BUG-083 review;
  network/roamed cache locations are refused for managed results while report
  definitions remain shareable.

## Alternatives and rationale

- **Treat cache path hash or OS user as authorization:** insufficient — a
  shared profile, copied cache or same OS user switching DB accounts/profiles
  can reuse rows computed under different permissions. Context binding is
  checked separately from parameters and the document path.
- **Persist raw endpoints/account names in the receipt for display or binding:**
  conflicts with privacy and credential exclusion; opaque keyed identities give
  binding without persisting sensitive metadata. A non-secret display label,
  if retained, must not be an authentication input.
- **Copy results into a local cache when importing/sharing:** would make shared
  data look like current verified results under the recipient's context;
  explicit historical/import labelling is required instead.
- **Add a centralized service now:** out of scope; local engine contracts must
  not treat the local cache namespace as an authorization boundary for a future
  service.

## Consequences and trade-offs

- Owner-private filesystem permissions are implemented in review under
  `BUG-083`; execution-context binding must still be implemented before
  production v3 activation. Existing development-era caches are not migrated
  automatically, are safely tightened when recognizable/owned, and remain
  context-unbound/unverified until context binding exists.
- Offline verification cannot detect later provider permission or data changes
  that leave local bytes/descriptor unchanged; UI wording must not claim
  "currently authorized".
- Context incompatibility leaves files on disk untouched for evidence; users
  must explicitly refresh or preserve/share a historical snapshot; confirmed
  invalidity is never overridden by context or legacy options.
- Key loss/rotation fails closed rather than silently accepting old results.

## Compatibility implications

A new execution-context scheme, scope or source-identity scheme is a new
capability; unknown schemes are refused rather than reinterpreted, and
service-managed results cannot be accepted as local `user-local` results. v1/v2
receipts and legacy caches keep their documented labels (`unverified
historical`/`content: not-checked`). No final compatibility baseline is
designated (`DESIGN-015`).

## Normative specification

`MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §1 (identity/ownership), §2
(private execution, context, scenarios, privacy acceptance), §5.3
(`executionContext`, `sources`), §8.3 (historical/legacy matrix). Proposed
schema `$defs/source`, `executionContext`, `parameter`.

## Enforcement and regression tests

- Existing: parameter declaration digest/value fingerprint tests in the CLI and
  `serve` suites; offline credential/provider non-contact tests.
- Owner-private filesystem enforcement added under BUG-083: unit/integration
  tests in `MAD/MADTests/MADPublicationIntegrityTests.m`,
  `Linux/Tests/MADPublicationIntegrityTests.m` and
  `Windows/Engine/Tests/MADPublicationIntegrityTests.m` cover creation/repair,
  preservation, protected containers, links/unexpected types, unrepairable
  directories, foreign Apple ACL stripping, Windows protected DACL/inheritance
  behavior, parameter keys and pins, and `error:NULL`; the compiled-CLI process
  suite `CLI/Tests/run-private-storage-tests.py` covers umasks 000/022/077,
  ordinary/zero-row/parameterized/composed reports, existing permissive
  read repair, refusals, failed/concurrent refresh, read-only consumption,
  explicit export destination preservation and `serve` pins. Raw platform
  evidence, including the Windows environment coverage limits, is retained in
  the private BUG-083 review.
- Added in R1.0D1.5: conformance fixtures reject raw endpoint/credential fields
  in `sources`/`executionContext` through the proposed schema and include
  semantic expectations for context-binding mismatch, source identity key
  mismatch and parameter binding; they are reference/specification assets, not
  production runtime tests.
- Pending: separate-user effective-access and non-elevated Windows runtime
  cases, DB-account/profile/override context cases, zero provider/credential
  events on direct context-incompatible attempts, explicit sharing/import, and
  native parameter UX (`UI-027`/`UI-104`/`UI-115`). The permission portion no
  longer lacks coverage; context separation remains unimplemented.

## Related issues, PRs and superseding decisions

`DESIGN-017` (primary pending decision), `BUG-083` (permissions),
`BUG-081` (case-probe namespace issue), `DESIGN-014` (receipt/context fields),
`DESIGN-016` (historical snapshots). PR #142 merged the design; PR #143 merged
revision-3 private source-identity clarifications.
