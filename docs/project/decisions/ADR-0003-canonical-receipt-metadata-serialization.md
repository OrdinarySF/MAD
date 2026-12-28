# ADR-0003 — Canonical receipt metadata serialization, checksum input and recorded-byte newline

- **Status:** Accepted — architectural direction; revision-3 strict parser, canonical serializer and `metadataSha256` implemented in R1.0D2A (in review); writer activation proposed
- **Decision date:** Not recorded separately; clarification recorded in the 2026-12-27 revision 3 specification
- **Recorded:** 2026-12-27
- **Owner / approval basis:** Engineering Director clarifications recorded in `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §0.1/§5.2; exact receipt v3 format remains subject to independent review and implementation acceptance
- **Normative specification:** [`../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md) §5.2, §5.7; proposed schema [`MAD_RECEIPT_V3_SCHEMA.json`](../design/MAD_RECEIPT_V3_SCHEMA.json)
- **Related records:** `DESIGN-014`, `DESIGN-017`, `BUG-083`, `DEBT-017`, PR #142, PR #143

## Problem and context

A metadata checksum must be reproducible across platforms and implementations,
independent of harmless JSON whitespace or key order, while still rejecting
ambiguous input. At the same time, the bytes written as `generation.json` are
what readers and cross-platform checkouts see. Revision 3 of the receipt v3
proposal therefore separates the canonical JSON inside the metadata digest input
(no trailing newline) from the recorded receipt file bytes (canonical JSON
followed by exactly one LF), and states explicit Unicode, number, string-escape
and duplicate-key rules.

## Decision

### Approved architectural direction

- Define one canonical JSON form for receipt metadata and recorded receipt bytes.
- Compute `metadataSha256` over a domain-separated UTF-8 input:
  `MAD-RECEIPT-METADATA-V3`, exactly one LF (`0x0A`), then the canonical JSON of
  the complete receipt with only the top-level `metadataSha256` omitted. The
  canonical JSON here has **no trailing newline**.
- Emit the complete receipt file as canonical JSON (including
  `metadataSha256`) in UTF-8 without BOM, followed by **exactly one trailing LF**
  and no other trailing whitespace.
- Validating the digest is accidental-corruption detection, not authentication:
  a coherent rewrite can recompute it.

### Proposed implementation details

- **Encoding / Unicode:** UTF-8 without BOM; valid Unicode scalar values only;
  reject unpaired surrogates and invalid UTF-8; never normalize (NFC/NFD/etc.).
- **Objects and arrays:** unique object keys, sorted by Unicode code-point
  sequence (equivalently UTF-8 byte order for valid scalars — not locale or
  UTF-16 code-unit order); arrays preserve order; no insignificant whitespace.
- **Strings:** escape only `"`, `\`, U+0008 `\b`, U+0009 `\t`, U+000A `\n`,
  U+000C `\f`, U+000D `\r`, and other U+0000–U+001F as `\u00xx` lowercase hex.
  Emit `/`, U+007F and all other scalar values literally as UTF-8; no
  non-ASCII `\uXXXX` escapes and no uppercase hex.
- **Numbers:** integral JSON number tokens only in `[-(2^53−1), 2^53−1]`;
  canonical form `0` or `-` + `[1-9][0-9]*` (no leading zeros, plus sign,
  fraction, exponent or negative zero). Receipts contain no floats, booleans or
  nulls.
- **Strict reader:** reject duplicate keys in any object (including escaped-
  equivalent keys), malformed/out-of-range numbers, invalid UTF-8/Unicode,
  trailing garbage and unknown/missing fields. Harmless key reordering and
  whitespace do not change the parsed value or digest; a reader may optionally
  require canonical bytes.

### Implemented today

- The revision-3 rules and four complete examples are published in the design
  document.
- **R1.0D2A (2026-12-27, branch `feat/r10d2a-receipt-v3-metadata`,
  implementation commit `20d42fafe`, in review):**
  `MAD/Source/MADReceiptV3JSON.{h,m}` implements the strict UTF-8/JSON parser
  (duplicate-key rejection before dictionary conversion including
  escaped-equivalent keys, surrogate/escape rules, exact canonical integer
  tokens and range, no booleans/nulls, documented 256-level nesting limit), the
  canonical serializer (code-point key order, explicit escapes, literal UTF-8,
  no normalization) and canonical receipt-file framing. `MADReceiptV3*.{h,m}`
  implements `metadataSha256` over the domain separator and canonical payload
  (no trailing newline), validates digest before semantic use and exposes
  exact payload/checksum-input/canonical-file bytes for parsed receipts. The
  production reader accepts benign key reordering and whitespace (semantic
  canonical digest) and does not require canonical input bytes; the canonical
  writer file form is implemented but no production path emits v3 receipts
  yet (D4 pending). Permanent Apple/Linux/Windows tests consume the committed
  D1.5 vectors and fixtures directly.
- R1.0D1.5 adds permanent conformance fixtures, independently fixed expected
  bytes/digests and a standard-library reference checker under
  `scripts/conformance/`. The fixtures protect the proposed contract, not a
  production implementation.

### Deferred or unresolved

- Approval/acceptance of the exact receipt v3 schema and serialization contract
  (`DESIGN-014`); whether production readers require canonical receipt-file
  bytes in addition to semantic equivalence; error-category naming for digest
  failures if the owner approves dedicated machine tokens.

## Alternatives and rationale

- **Include the trailing LF in the metadata digest input:** would couple the
  digest payload to file framing and make the "payload" and "file" bytes easy to
  confuse; distinguishing them keeps `metadataSha256` over the metadata value
  and file framing explicit. The domain separator plus one LF prevents domain
  confusion.
- **Rely on `json.dumps`/platform JSON defaults:** different runtimes escape
  non-ASCII, emit uppercase hex or escape `/` inconsistently and sort strings by
  UTF-16 code units. Explicit canonical rules are required for cross-platform
  agreement.
- **Sort keys by UTF-16 code units or locale:** breaks the code-point order
  required for deterministic cross-platform bytes; the supplementary/BMP vector
  demonstrates the difference.
- **Unicode normalization before hashing:** would silently merge distinct
  composed/decomposed spellings and change metadata; no normalization is
  applied.
- **Sign the receipt:** authenticity/key management is outside the initial
  integrity objective (ADR-0002).

## Consequences and trade-offs

- Exact-byte fixtures must survive Git line-ending conversion; the fixture tree
  carries a `.gitattributes` `-text` rule and expected byte values include
  base64/length/SHA-256 so a transformed checkout fails loudly.
- Duplicate keys and escaped-equivalent keys are rejected rather than "last key
  wins", avoiding ambiguity.
- Canonicalization errors are reported before semantic use; the digest cannot
  prevent a coherent rewrite.

## Compatibility implications

A future change to domain separator, escaping, number scope or newline rules
requires a new receipt version or capability and a superseding ADR; old receipts
must never be reinterpreted under new rules. Canonical bytes are part of the
proposed rev3 format; cross-platform checkouts and readers must handle UTF-8
without BOM identically. v1/v2 receipts do not use this contract.

## Normative specification

`MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §5.2 (canonical serialization,
`metadataSha256`, strict parsing) and §5.7 (four examples). Proposed schema
`MAD_RECEIPT_V3_SCHEMA.json` (`sha256` pattern, `metadataSha256`).

## Enforcement and regression tests

- Added in R1.0D1.5:
  - `scripts/conformance/receipt_v3_conformance.py` — standard-library strict
    parser, canonical serializer, digest and schema/semantic reference checks;
    optional `jsonschema` Draft202012 validation when supplied by the operator.
  - `scripts/conformance/fixtures/receipt-v3/examples/*` — four complete
    examples with fixed payload/checksum-input/receipt-file bytes (base64),
    lengths and SHA-256 values.
  - `scripts/conformance/fixtures/receipt-v3/canonicalization/` — generic
    canonicalization vectors separated from schema-valid receipts, including
    Unicode ordering, surrogate handling, number boundaries, duplicates and
    newline/framing negatives.
  - `scripts/conformance/receipt_v3_conformance_test.py` — unit tests and
    temporary-mutation failure proof.
- The four published example checksums were independently recomputed with
  standard-library `hashlib` and a separately constructed canonical serializer
  in the R1.0D1.5 evidence; they matched without changing the examples.
- Pending: D2 production reader/parser implementation must consume these fixed
  fixtures and match `metadataSha256`/canonical bytes on macOS, Linux and
  Windows.

## Related issues, PRs and superseding decisions

`DESIGN-014` (receipt v3 fields, verification timing and error contracts),
`DEBT-017` (permanent production acceptance tests). PR #142 merged R1.0C;
PR #143 merged R1.0D1 revision-3 clarifications and the streaming SHA-256
component.
