# ADR-0004 — Private results by default, shared definitions, explicit distribution and separate execution/access context

- **Status:** Accepted — architectural direction; private-store and context details proposed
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

- Existing cache roots are normally per OS user and namespaces hash the
  canonical document path; v2 receipts record parameter declaration digest and
  keyed value fingerprint and source endpoint metadata, but no authorization
  context identity and no owner-only permission enforcement. `BUG-083` is open.
- Existing parameter identity prevents plaintext value persistence and detects
  value mismatch within the same cache key; it does not bind the execution
  account/profile/session.
- No private store, context binding or explicit sharing contract is
  implemented; `DESIGN-017` remains a pending owner decision.

### Deferred or unresolved

- Exact local descriptor fields, key derivation/rotation, Windows ACL and
  network-share policy, whether a non-secret display label is retained, legacy
  cache treatment and explicit share/import UX — all tracked in `DESIGN-017`
  and `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §11 rows 5–6.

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

- Private file permissions and context binding must be implemented before
  production v3 activation; existing development-era caches are not migrated
  automatically and are treated as unverified/context-unbound or refreshed.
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
  `serve` suites; offline credential/provider non-contact tests. None verifies
  private permissions or authorization-context separation.
- Added in R1.0D1.5: conformance fixtures reject raw endpoint/credential fields
  in `sources`/`executionContext` through the proposed schema and include
  semantic expectations for context-binding mismatch, source identity key
  mismatch and parameter binding; they are reference/specification assets, not
  production runtime tests.
- Pending: permission/ACL tests across macOS/Linux/Windows, separate-user and
  DB-account/profile/override context cases, zero provider/credential events on
  offline attempts, and native parameter UX (`UI-027`/`UI-104`/`UI-115`).

## Related issues, PRs and superseding decisions

`DESIGN-017` (primary pending decision), `BUG-083` (permissions),
`BUG-081` (case-probe namespace issue), `DESIGN-014` (receipt/context fields),
`DESIGN-016` (historical snapshots). PR #142 merged the design; PR #143 merged
revision-3 private source-identity clarifications.
