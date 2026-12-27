# ADR-0009 — Explicitly preserved historical snapshots as a separate future lifecycle

- **Status:** Accepted — future product direction (D4); format and UI not designed or implemented
- **Decision date:** Not recorded separately; owner direction D4 recorded 2026-12-21 in `MAD_RESULT_INTEGRITY.md`
- **Recorded:** 2026-12-27
- **Owner / approval basis:** Owner-approved future product proposal D4 (`MAD_RESULT_INTEGRITY.md` §4) and Engineering Director direction item 9; compatibility baseline deferral D2
- **Normative specification:** [`../design/MAD_RESULT_INTEGRITY.md`](../design/MAD_RESULT_INTEGRITY.md) §2 (D2), §4 (D4); [`../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md) §8.2–§8.4, §9.2
- **Related records:** `DESIGN-015`, `DESIGN-016`, `DESIGN-017`, `BUG-079`, `UI-115`, `DEBT-016`, PR #142

## Problem and context

Users may need to preserve a report's data for a specific occasion (for example
a quarterly closing) and reopen it offline later. Today materialized rows live
in an engine-managed disposable cache; the portable `.mad` document holds the
definition/layout and connection references but never materialized results.
Cache pruning, later refreshes or source changes can remove or replace cached
rows, and copying a cache directory is not an explicit user preservation
contract. Distinguishing a user-owned historical snapshot from a disposable
working cache is therefore an architectural lifecycle decision.

## Decision

### Approved architectural direction

Keep three result categories distinct:

| Category | Owner / location | Verification | Lifetime | Sharing |
|---|---|---|---|---|
| **Working/session result** | Operation/process session (memory/private temp); no v3 receipt | Unverified; structural checks only | Disposable on replace/exit; explicit promotion creates managed publication with recorded provenance | Never implicit; private session |
| **Managed published result** | Private local cache store per execution context; receipt v3 (or retained v1/v2) | v3 content-verified when consumed; v1/v2/legacy labelled unverified historical | Cache generation disposable per prune/pins policy; not a historical archive | Private by default; explicit share/export |
| **Explicitly preserved historical snapshot** | Future user-created immutable bundle independent of cache pruning | Snapshot manifest/content identity captured at creation; reopened read-only offline; historical label; no current-authorization claim | User-controlled retention/deletion; cache pruning never deletes it | Explicit user sharing/export; private by default |

- A historical snapshot is a user-explicit bundle (definition/layout revision,
  execution provenance, result entries/content identities, field/storage
  versions, confidentiality-scoped metadata and optional rendered artifact),
  not a copy of the machine-local cache directory.
- The format, file extension, UI, consent/confidentiality rules, retention
  policy and save defaults are **not designed or authorized** here; requirements
  are recorded for `DESIGN-016`.
- Preserve existing historical/legacy offline results where practical without
  promising permanent support for development-era formats; no formal
  compatibility baseline is designated (`DESIGN-015`, D2).
- Confirmed invalid modern data is never consumable through a legacy or
  historical option; unattended/automated processing must not silently accept
  unverified historical data; explicit labelled recovery/opt-in policy remains a
  pending owner decision (`DESIGN-014` D5).

### Proposed / recorded future requirements (DESIGN-016)

The design document §8.4 records requirements only: embed/reference the exact
definition/layout revision needed offline; preserve execution provenance
(execution ID/`executedAt`, original publication identity, source classification
and opaque identities, parameter/context policy); preserve root and all
contributing node entries with content SHA-256/byte lengths and storage/logical
field contract versions; never include credentials, local parameter/context
keys, `.publication-param.key`, session tokens, raw hostnames/ports/database
paths/names/instance/account names or other secrets; mark snapshots created
from unverified/v1/v2/session results as unverified historical; optional frozen
rendered artifact clearly labelled; user-controlled deletion/sharing; offline
read-only opening with zero provider/credential events; independent snapshot
manifest version with refusal of unknown versions; not dependent on local keys,
stable map, telemetry, `.madac` caches or absolute machine paths.

### Implemented today

- None of the snapshot capability exists. Current portable document and cache
  separation remains in force: `.mad` never carries materialized results;
  caches are disposable; v1/v2 receipts and legacy caches keep their existing
  labels/behavior. No snapshot format, extension, manifest or UI is implemented.
  R1.0D2A (2026-12-27, implementation commit `20d42fafe`, in review) adds
  receipt v3 metadata only; it implements no snapshot behavior and leaves
  `DESIGN-016` pending.

### Deferred or unresolved

- `DESIGN-016` (owner decision whether/when to pursue snapshots; format,
  consent/confidentiality, compatibility, UI, retention).
- `DESIGN-015` (when to commit a formal compatibility baseline and which
  container/store/receipt/field-type/snapshot representations it covers).
- Legacy/unverified opt-in and unattended refusal policy (D5,
  `DESIGN-014`); exact confidentiality/parameter-value policy for snapshots
  (`DESIGN-016`).

## Alternatives and rationale

- **Treat the managed cache directory as an archive:** cache entries are
  disposable/prunable and machine/context-bound; retaining them as history
  would confuse lifetime, privacy and verification guarantees and does not
  provide portability.
- **Store materialized results inside `.mad` by default:** violates explicit
  consent, portability and credential/confidentiality boundaries; saving
  definitions and data together must be an explicit user action, never a silent
  default.
- **Rely on local context/parameter keys for snapshot verification:** keys are
  non-portable and must never travel with shared snapshots; snapshot content
  integrity and manifest integrity must remain independently verifiable while
  local keyed bindings are recorded as non-portable provenance.
- **Design/implement a snapshot format now:** out of scope; requirements are
  recorded so future work starts from the right lifecycle boundaries.

## Consequences and trade-offs

- Future snapshots carry business data outside the managed cache and may
  contain confidential records; consent, warnings, access permissions and
  transfer/sharing policy must be decided before implementation.
- Snapshot compatibility obligations are separate from mutable cache receipt
  versions but embed/refuse unsupported receipt/field/storage versions; no
  permanent baseline is promised today.
- Reopening a snapshot cannot prove live provider permissions or later source
  changes; UI must label it as historical offline data and never silently
  refresh/reconnect/update in place.
- Confirmed invalid content remains refused; historical labelling never
  overrides integrity failures.

## Compatibility implications

A future snapshot manifest has its own version independent of the cache receipt
and records the receipt/field/storage versions it embeds; readers must refuse
unknown versions/capabilities instead of guessing. v1/v2/legacy results remain
labelled unverified historical where read support is retained; no permanent
support commitment for development-era formats is adopted. Snapshot format/UI
changes will need a new ADR/specification when approved.

## Normative specification

`MAD_RESULT_INTEGRITY.md` §2 (D2 compatibility deferral), §4 (D4 snapshot
proposal). `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §8.2 (three result
categories), §8.3 (historical/compatibility matrix and opt-in/unattended
policy), §8.4 (future snapshot requirements), §9.2 (separate version
boundaries).

## Enforcement and regression tests

- Existing: none for snapshots (capability not implemented). Current cache
  separation/layout/publication tests continue to protect existing behavior.
- Added in R1.0D1.5: no snapshot fixtures; receipt conformance fixtures include
  content-identity and presentation-only revision expectations that a future
  snapshot manifest can reuse, and explicitly do not claim snapshot
  compatibility.
- Pending: DESIGN-016 format/UI/consent/compatibility acceptance and UI-115
  coverage; no implementation is authorized by this ADR.

## Related issues, PRs and superseding decisions

`DESIGN-016` (primary future owner decision), `DESIGN-015` (compatibility
baseline), `DESIGN-014` (D5 legacy policy), `BUG-079` (stripped modern/legacy
ambiguity), `UI-115` (proposed snapshot UI coverage). PR #142 merged the
recorded requirements; no production change authorized.
