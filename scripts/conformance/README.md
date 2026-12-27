# Receipt v3 conformance assets

Permanent, compact, independently verifiable fixtures and a reference checker
for the **proposed** receipt v3 revision-3 contract in merged PR #143:

- Specification: [`docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](../../docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md) §5.2–§5.7, §8.1
- Proposed JSON Schema: [`docs/project/design/MAD_RECEIPT_V3_SCHEMA.json`](../../docs/project/design/MAD_RECEIPT_V3_SCHEMA.json)
- Architecture rationale: [`docs/project/decisions/ADR-0002`](../../docs/project/decisions/ADR-0002-whole-file-sha256-content-binding.md), [`ADR-0003`](../../docs/project/decisions/ADR-0003-canonical-receipt-metadata-serialization.md), [`ADR-0005`](../../docs/project/decisions/ADR-0005-immutable-execution-provenance.md)

These assets check the **proposed specification** only. Receipt v3 production
reading, writing, verified-result consumption and SQLite content verification
are **not implemented**; no runtime coverage of unimplemented production
behavior is claimed. Fixtures requiring R1.0D2–D4 integration identify
themselves as pending enforcement.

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
