# Receipt v3 conformance assets

Permanent, compact, independently verifiable fixtures and a reference checker
for the **proposed** receipt v3 revision-3 contract in merged PR #143:

- Specification: [`docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](../../docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md) §5.2–§5.7, §8.1
- Proposed JSON Schema: [`docs/project/design/MAD_RECEIPT_V3_SCHEMA.json`](../../docs/project/design/MAD_RECEIPT_V3_SCHEMA.json)
- Architecture rationale: [`docs/project/decisions/ADR-0002`](../../docs/project/decisions/ADR-0002-whole-file-sha256-content-binding.md), [`ADR-0003`](../../docs/project/decisions/ADR-0003-canonical-receipt-metadata-serialization.md), [`ADR-0005`](../../docs/project/decisions/ADR-0005-immutable-execution-provenance.md)

These assets check the **proposed revision-3 specification**. R1.0D2A
(implementation commit `20d42fafe` plus independent-review correction `0e2c8a7bd`, in review) implements receipt v3 metadata
reading, canonical serialization and semantic validation in
`MAD/Source/MADReceiptV3*.{h,m}` and its permanent native suites consume these
fixtures directly on Apple, Linux and Windows (see "Production coverage"
below). Receipt v3 writing/publication, verified-result ownership, SQLite
content verification and consumer/delivery integration remain **not
implemented**; fixtures requiring R1.0D2B–D4 integration identify themselves as
pending enforcement.

## Run

```sh
# Standard-library core checks (macOS, Linux, Windows)
python3 -I scripts/conformance/receipt_v3_conformance.py

# Checker unit tests and temporary-mutation failure proof
python3 -I scripts/conformance/receipt_v3_conformance_test.py

# Optional full Draft 2020-12 schema cross-check where jsonschema is installed
python3 scripts/conformance/receipt_v3_conformance.py --use-jsonschema
```

`--use-jsonschema` is an optional development validation path; it is not a
production dependency. The standard-library schema subset checks the same
schema file for normal operation. `--fixtures PATH` can point at an isolated
copy; `--root PATH` selects the repository root containing the schema file.

The checker is read-only. It never regenerates or overwrites expected answers;
fixed expected values live in the committed fixtures.

## Validation layers

Fixture outcomes separate five layers so a rejection is attributed honestly:

1. **JSON lexical validation** — UTF-8 without BOM, RFC 8259 grammar, string
   escapes and surrogate pairing, raw control-character rejection, duplicate
   keys (including nested and escaped-equivalent keys), valid number tokens.
2. **Envelope/unsupported and JSON Schema validation** — version, row storage,
   integrity algorithm, known required capabilities and column types; exact
   schema fields via the committed Draft 2020-12 schema (stdlib subset, with
   optional full `jsonschema` cross-check). Unknown future constructs are
   classified `unsupported_publication` before consumption.
3. **Canonical metadata digest validation** — canonical JSON value rules
   (integer-only JSON-safe numbers, code-point key order, explicit escaping,
   no Unicode normalization), the domain separator `MAD-RECEIPT-METADATA-V3`
   followed by exactly one LF, canonical payload with no trailing newline,
   `metadataSha256`, and canonical receipt file bytes ending in exactly one LF.
4. **Reference semantic validation using fixture facts** — capability ordering/
   baseline, timestamp order/calendar validity, parameter presence/binding,
   execution-definition/context/source facts, node plan completeness, unique
   generations/files, query-identifier and filename associations, column rules,
   retained-map marker/digest associations, stale auxiliary map and
   presentation-only revision warnings. Facts stand in for document, source,
   map and context facts; this is not production enforcement.
5. **Future integration validation** — same-count row substitution,
   retained-map substitution and the coherent-rewrite boundary. Expectations
   are fixed and checked at the digest-comparison/fixture-data level only; real
   verified database consumption is pending R1.0D2–D4.

Generic canonicalization vectors live under `fixtures/receipt-v3/canonicalization/`
and are kept separate from complete receipts so schema-invalid strings never
masquerade as positive receipts. The four complete synthetic examples live under
`fixtures/receipt-v3/examples/` and carry exact canonical payload, checksum input
and serialized receipt file bytes as base64 plus byte lengths and SHA-256.

## Determinism and Windows line endings

`fixtures/receipt-v3/.gitattributes` marks the fixture tree `-text`, so Git
does not convert line endings on checkout. Exact byte expectations are stored
as base64 plus length/SHA-256 as well, so a platform checkout that transforms
bytes still fails loudly instead of silently changing an expected digest. The
referenced schema file is protected by `docs/project/design/.gitattributes`
(`-text`) and its SHA-256 is recorded in `cases.json`; if the schema changes,
fixtures must be deliberately reviewed rather than silently regenerated.

Expected values are independently fixed reference values computed with
hand-written canonical serializers and established library SHA-256
implementations (standard-library Python `hashlib` in the checker and an
independent Node.js implementation during construction), never from
`MADStreamingSHA256` or future production receipt code. The four published
example checksums were independently cross-checked and matched without changing
the examples.


## Production coverage (R1.0D2A, 2026-12-27)

`MAD/MADTests/MADReceiptV3Tests.m`, `Linux/Tests/MADReceiptV3Tests.m` and
`Windows/Engine/Tests/MADReceiptV3Tests.m` exercise the committed fixtures
directly; expected bytes, digests and outcomes are read from the fixtures and
never regenerated by the implementation under test.

| Corpus / behavior | Disposition | Production evidence |
|---|---|---|
| Four complete examples (`ordinary`, `parameterized`, `composed`, `zero-row`) | Production-tested | Exact canonical payload/checksum-input/canonical-file bytes, lengths, SHA-256 and `metadataSha256`; typed model fields; full contextual validation against each bundle's fixed facts; reparse stability; framing acceptance |
| 55 receipt cases: 3 accepted (1 plain, 2 documented warnings), 17 schema-shaped rejections (16 `malformed_receipt`, 1 `incomplete_publication` for a non-committed persisted state), 5 unsupported constructs, 5 metadata-digest failures, 22 `inconsistent_metadata`, 1 `incomplete_publication`, 1 `context_incompatible`, 1 `definition_incompatible` | Production-tested | Every case exercised through `MADReceiptV3ValidateReceipt`, with supplied and `error:NULL` error slots, `result:NULL`, parse/validation consistency and structured result assertions |
| 40 canonicalization vectors (10 positive, 30 negative) and 4 receipt-file framing vectors | Production-tested | Exact canonical bytes/length/SHA-256 or rejection reason and error code; `reason:NULL`; example-derived framing mutations |
| Duplicate/escaped-equivalent keys, invalid UTF-8/BOM/surrogates/control characters/trailing garbage, exact integer/boolean/null and nesting/limit handling | Production-tested | Direct receipt mutations plus generic vectors; `error:NULL` paths; documented nesting boundary 256/257 |
| Coherent semantic mutations with recomputed `metadataSha256` (column encoding/scale/type, publication identity collision, timestamp order/calendar) and stale-digest mutation | Production-tested | Canonical mutated receipts derived from fixed example bytes; expected categories/reasons fixed by assertions |
| Context/source classification clarifications (internal source keyId contradiction vs external context mismatch, keyId/binding, definition mismatch) | Production-tested | Direct assertions on classification order and outcomes |
| Evidence availability, checked-facts honesty, optional map content identity, auxiliary stable-map marker, document revision warning | Production-tested | Missing-evidence variants, marker states/digests/lengths, warning tokens and checked-facts bitmask assertions |
| Diagnostic privacy and checked-fact completion | Production-tested | Private-looking sentinel names/values in root/nested/column unexpected members, malformed and valid dynamic node identifiers, known-field value and map-marker diagnostics; exact checkedFacts success, failure, collection-level, evidence-unavailable, warning-only and error:NULL matrix |
| Map-marker dictionary parsing/validation and observation contracts | Production-tested | Valid/malformed dictionaries, boolean/floating/negative version rejection, mutable dictionary/string isolation, programmer-error exceptions |
| Mutable input isolation, repeated/concurrent independent operations, legacy v1/v2 reader refusal of a v3 generation receipt | Production-tested | Data/dictionary/array/string mutation after parse/expectation construction; 20 repeated cycles; 8 concurrent independent validations; `MADPublicationReadReceipt` returns `Invalid` + `E_GENERATION` and never legacy |
| Optional Draft 2020-12 `jsonschema` cross-check and reference semantic checker | Reference-only | Optional development check; production implements its own strict schema validator and does not depend on Python/`jsonschema` |
| Same-count row substitution, retained-map byte substitution, coherent-rewrite boundary (`integration/expectations.json`) | Deferred to D2B (verified-result ownership/content verification) and D3/D4 | Fixture/digest expectations only in production tests; receipt-side retained-map association mismatch is covered; no file hashing or SQLite consumption is claimed |
| Production writer emission, publication commit/lock/lease behavior, map marker writing | Deferred to D4 | No v3 publication is enabled; existing writers remain v1/v2 |
| Verified/legacy/context/unverified consumer states, save/edit/promotion, delivery guarantees | Deferred to D3 (and D5/D6) | No ordinary product consumption of v3 results is enabled |
| Derived layout identity v2 | Deferred to D5 | No layout storage changes |
| Historical snapshots | Deferred to DESIGN-016 | No snapshot format or UI |
