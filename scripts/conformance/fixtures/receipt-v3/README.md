# Receipt v3 conformance fixture inventory

Specification contract: proposed revision 3 only, recorded in
[`../../../../docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](../../../../docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md)
and schema
[`../../../../docs/project/design/MAD_RECEIPT_V3_SCHEMA.json`](../../../../docs/project/design/MAD_RECEIPT_V3_SCHEMA.json).
Not approved or implemented as a production format; production enforcement is
pending R1.0D2–D4.

## Layout

| Path | Contents |
|---|---|
| `cases.json` | Manifest: schema reference/SHA-256, baseline capabilities, known types/encodings, per-bundle fixed facts, 55 receipt cases with expected layer outcomes, canonicalization and integration pointers. |
| `examples/{ordinary,parameterized,composed,zero-row}/receipt.json` | Four complete synthetic receipts from specification §5.7. |
| `examples/*/expected.json` | Fixed domain separator, canonical metadata payload bytes, checksum input bytes, expected `metadataSha256`, canonical serialized receipt file bytes (base64 + length + SHA-256), explanation and pending enforcement. |
| `positive/` | Complete schema-valid receipts for permitted whitespace/key reordering and the presentation-only revision warning. |
| `negative/schema/` | Complete receipts rejected by the JSON Schema (missing/extra/uppercase fields, timestamp shape, pending state, zero length, negative count, bad encoding, missing node query ID, unknown root query ID, missing execution, wrong storage version, missing baseline capability, prohibited raw endpoint/credential metadata, unknown version/algorithm). |
| `negative/metadata-digest/` | Schema-valid receipts with wrong domain separator, missing/extra domain newline, payload trailing newline or altered digest. |
| `negative/semantic/` | Schema/digest-valid receipts exercising timestamp contradiction/invalid calendar date, unsorted capabilities, unknown required capability/column type, missing/extra/mismatched nodes, duplicate/mismatched generations and files, swapped entries, retained-map substitution, substituted existing generation, map marker mismatches/missing marker, source identity/context/definition/parameter binding, presentation-only warning and stale auxiliary map. |
| `canonicalization/vectors.json` + `inputs/` | Generic canonicalization vectors separated from complete receipts: empty strings, escaping, controls, non-ASCII, supplementary Unicode, scalar vs UTF-16 key order, composed/decomposed spellings, nesting/whitespace, duplicate/escaped-equivalent keys, invalid UTF-8/unpaired surrogates, number boundaries and non-canonical numbers, plus receipt-file framing negatives. |
| `integration/expectations.json` | Pending R1.0D2–D4 expectations for same-count row substitution, retained-map substitution and the coherent-rewrite boundary; fixture-level digest expectations only. |
| `.gitattributes` | `* -text` to prevent Git line-ending conversion of exact-byte inputs. |

## Expected-outcome fields in `cases.json`

Each receipt case records the bundle whose fixed facts stand in for external
document, source, map and context facts, plus expected values for:

- `jsonLexical` — strict RFC 8259/UTF-8/duplicate/Unicode parsing.
- `envelope` — `supported` or `unsupported_publication` for known-future version,
  storage, algorithm, capability or column type.
- `jsonSchema` — validation against the committed Draft 2020-12 schema.
- `metadataDigest` — `valid`, `invalid` or `not_evaluated` when earlier layers
  block digest semantics.
- `semantic` — `accepted`, `accepted_with_warning`, or a failure category
  (`inconsistent_metadata`, `incomplete_publication`,
  `definition_incompatible`, `context_incompatible`) from the reference semantic
  checks; `not_evaluated` when an earlier layer fails.

`pendingEnforcement` or equivalent descriptions identify expectations that need
future production D2–D4 enforcement. The reference checker validates fixture
data and independent expectations; it must not be described as a production
receipt reader or writer. Empty-string canonicalization is exercised by generic
canonicalization vectors because the proposed receipt schema requires non-empty
strings for its constrained string fields.
