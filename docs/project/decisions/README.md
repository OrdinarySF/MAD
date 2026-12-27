# Architecture Decision Records

This directory preserves MAD's consequential architectural decisions and the
reasoning behind them. It is a lightweight, permanent history, not a second
specification or policy authority.

## What belongs here, and what does not

| Record | Answers |
|---|---|
| Architecture Decision Record (this directory) | Why a consequential architectural direction was chosen, what was traded away, and how compatibility and enforcement are handled. |
| Design specifications under [`../design/`](../design/) | The exact technical contract, field layout, algorithms and validation steps. These remain authoritative for precise normative detail. |
| [`../registers/DESIGN_ISSUES.md`](../registers/DESIGN_ISSUES.md) | Unresolved decisions, options, costs and the owner who must decide them. |
| [`../registers/BUGS.md`](../registers/BUGS.md), [`TECHNICAL_DEBT.md`](../registers/TECHNICAL_DEBT.md), [`TASKS.md`](../registers/TASKS.md) | Defects, maintainability costs and the approved engineering queue. |

An ADR records a decision and its rationale; it never replaces the detailed
specification, and it does not authorize implementation. An entry is created
when a decision is consequential to persistent formats, serialization,
numerical meaning, publication, execution identity, historical interpretation,
or public machine contracts. Routine bug fixes and ordinary implementation
details do not need an ADR.

## Status and evidence labels

Each ADR states its status and separately distinguishes:

- **Approved architectural direction** — the direction approved by the owner or
  Engineering Director, as recorded in the authoritative design record.
- **Proposed implementation details** — contracts or mechanisms still awaiting
  approval or implementation acceptance. The exact receipt v3 format is in this
  category.
- **Implemented today** — behavior present in the repository, with its merge
  record and scope.
- **Deferred or unresolved** — details tracked in `DESIGN_ISSUES.md` or a
  future proposal.

Permitted ADR statuses:

- **Proposed** — under discussion; not yet an accepted direction.
- **Accepted** — direction accepted. The rationale is historical and stays in
  place; factual and editorial corrections are welcome without ceremony.
- **Superseded by ADR-NNNN** — replaced by a later decision. The superseding
  record states what changed; the older record is retained rather than rewritten.

Do not invent approval dates. Record a decision date only when it is documented;
otherwise state that it was not recorded separately and cite the authoritative
record where the direction appeared.

## Lifecycle

1. Copy [`template.md`](template.md) to the next unused number.
2. Fill in context, decision, alternatives, consequences, compatibility,
   normative specification and enforcement.
3. Update the index below.
4. If a later decision replaces an accepted ADR, create a new superseding ADR
   (do not renumber or delete the older record) and update both status lines.
5. Run the Tier 0 checks listed in `.claude/skills/mad-verify/SKILL.md`.

Numbers are stable and never reused. Filenames use
`ADR-NNNN-short-title.md`.

## Index

| ID | Title | Status | Recorded | Normative specification |
|---|---|---|---|---|
| [ADR-0001](ADR-0001-sqlite-result-storage-and-version-boundaries.md) | SQLite result storage with independent physical-storage and logical-field version boundaries | Accepted — architectural direction; implementation proposed/deferred | 2026-12-27 | `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §5.3, §5.5, §9.2–§9.3 |
| [ADR-0002](ADR-0002-whole-file-sha256-content-binding.md) | Whole-file SHA-256 binding of finalized result files and retained maps | Accepted — architectural direction; implementation proposed | 2026-12-27 | `MAD_RESULT_INTEGRITY.md` §3; `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §3, §5.3–§5.4, §8.1 |
| [ADR-0003](ADR-0003-canonical-receipt-metadata-serialization.md) | Canonical receipt metadata serialization, checksum input and recorded-byte newline | Accepted — architectural direction; exact revision-3 format proposed | 2026-12-27 | `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §5.2, §5.7 |
| [ADR-0004](ADR-0004-private-results-and-separate-execution-context.md) | Private results by default, shared definitions, explicit distribution and separate execution/access context | Accepted — architectural direction; owner-private filesystem storage implemented in review (BUG-083); context details proposed | 2026-12-27 | `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §1, §2, §5.3, §8.3 |
| [ADR-0005](ADR-0005-immutable-execution-provenance.md) | Immutable execution provenance, separate execution/publication time and presentation-only edits | Accepted — architectural direction; implementation proposed | 2026-12-27 | `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §1, §7, §8.1 |
| [ADR-0006](ADR-0006-engine-owned-verified-result-lifetime.md) | Engine-owned verified-result lifetime and connection ownership; no pathname reopen inherits verification | Accepted — architectural direction; adapters proposed | 2026-12-27 | `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §3.3–§3.6, §6.2, §6.6 |
| [ADR-0007](ADR-0007-receipt-publication-authority-and-lock-discipline.md) | Receipt publication authority, short commit lock, supersession and post-commit maintenance | Accepted — architectural direction; commit sequence proposed | 2026-12-27 | `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §3.1, §4.1–§4.5 |
| [ADR-0008](ADR-0008-derived-layout-verification-and-activation.md) | Derived-layout verification and activation prerequisites | Accepted — architectural direction; layout v2 and activation work proposed | 2026-12-27 | `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §9.1–§9.2, §10.1; `MAD_LAYOUT_CACHE.md` |
| [ADR-0009](ADR-0009-explicit-historical-snapshots.md) | Explicitly preserved historical snapshots as a separate future lifecycle | Accepted — future product direction; format and UI not designed or implemented | 2026-12-27 | `MAD_RESULT_INTEGRITY.md` §2 (D2), §4 (D4); `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §8.2–§8.4, §9.2 |

## Compatibility-sensitive review

Persistent formats, serialization, numerical meaning, publication, execution
identity, historical interpretation and public machine contracts require the
lightweight review in
[`mad-engineering-review`](../../../.claude/skills/mad-engineering-review/SKILL.md).
Record a new ADR when the review establishes a new consequential decision or
the decision must be superseded. The ACCIDENTAL-integrity boundary and deferred
compatibility baseline in `ADR-0002` and `ADR-0009` apply to all related
records: no authenticity, malicious-replacement resistance, power-loss
durability or final historical-snapshot compatibility is claimed.

## Conformance assets

Independently verifiable receipt v3 fixtures, expected values and a
standard-library reference checker live under
[`scripts/conformance/`](../../../scripts/conformance/README.md). They test the
proposed revision-3 contract only; they do not claim production receipt v3
enforcement exists.
