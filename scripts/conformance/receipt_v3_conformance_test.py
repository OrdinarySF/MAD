#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Tests for the receipt v3 conformance reference checker.

Run with: python3 -I scripts/conformance/receipt_v3_conformance_test.py

Includes a permanent temporary-copy mutation proof: alterations to fixtures or
fixed expected values must make the checker fail.  Committed fixtures are never
modified.
"""
import base64
import contextlib
import io
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import receipt_v3_conformance as checker

REPO_ROOT = HERE.parents[1]
FIXTURES = HERE / "fixtures" / "receipt-v3"


class CanonicalizationTest(unittest.TestCase):
	def canonical(self, value):
		parsed = checker.parse_json_bytes(value.encode("utf-8") if isinstance(value, str) else value)
		return checker.canonical_bytes(checker.plain_values(parsed))

	def test_code_point_order_not_utf16_order(self):
		result = self.canonical('{"\\ud800\\udc00":1,"\\ue000":2,"\\uffff":3}')
		self.assertEqual(result.decode("utf-8"), '{"\ue000":2,"\uffff":3,"\U00010000":1}')

	def test_composed_and_decomposed_stay_distinct(self):
		result = self.canonical('{"é":1,"e\\u0301":2}')
		self.assertEqual(result.decode("utf-8"), '{"e\u0301":2,"é":1}')

	def test_escape_rules(self):
		result = self.canonical(r'{"s":"\"\\\/\u0000\u0008\u0009\u000a\u000b\u000c\u000d\u001f\u007f/é"}')
		self.assertEqual(result, b'{"s":"\\"\\\\/\\u0000\\b\\t\\n\\u000b\\f\\r\\u001f\x7f/\xc3\xa9"}')

	def test_duplicate_keys_rejected_including_escaped_equivalent(self):
		for text in ('{"a":1,"a":2}', '{"o":{"z":1,"z":2}}', '{"a":1,"\\u0061":2}'):
			with self.assertRaises(checker.JsonParseError) as caught:
				checker.parse_json_bytes(text.encode("utf-8"))
			self.assertEqual(caught.exception.reason, "duplicate_key")

	def test_unpaired_surrogates_and_invalid_utf8_rejected(self):
		for text in (r'{"a":"\ud800"}', r'{"a":"\udc00"}', r'{"a":"\ud800\u0041"}'):
			with self.assertRaises(checker.JsonParseError) as caught:
				checker.parse_json_bytes(text.encode("utf-8"))
			self.assertEqual(caught.exception.reason, "invalid_unicode")
		for raw in (b'{"a":"\xc0\xaf"}', b'{"a":"\xed\xa0\x80"}', b'\xef\xbb\xbf{"a":1}'):
			with self.assertRaises(checker.JsonParseError) as caught:
				checker.parse_json_bytes(raw)
			self.assertIn(caught.exception.reason, ("invalid_utf8", "bom"))

	def test_number_rules(self):
		for text in ('0', '-1', '9007199254740991', '-9007199254740991'):
			parsed = checker.parse_json_bytes(text.encode("utf-8"))
			checker.canonical_bytes(checker.plain_values(parsed))
		for text, reason in (
			('1.0', 'number_not_canonical'),
			('1e2', 'number_not_canonical'),
			('-0', 'number_not_canonical'),
			('9007199254740992', 'number_out_of_range'),
			('-9007199254740992', 'number_out_of_range'),
			('true', 'unsupported_value_type'),
			('null', 'unsupported_value_type'),
		):
			parsed = checker.parse_json_bytes(text.encode("utf-8"))
			with self.assertRaises(checker.CanonicalError) as caught:
				checker.canonical_bytes(checker.plain_values(parsed))
			self.assertEqual(caught.exception.reason, reason)

	def test_receipt_file_framing(self):
		body = b'{"a":1}'
		self.assertEqual(checker.check_canonical_receipt_file(body + b"\n"), (True, None))
		self.assertEqual(checker.check_canonical_receipt_file(body), (False, "missing_trailing_lf"))
		self.assertEqual(checker.check_canonical_receipt_file(body + b"\n\n"), (False, "extra_trailing_lf"))
		self.assertEqual(checker.check_canonical_receipt_file(body + b"\r\n"), (False, "crlf_ending"))
		self.assertEqual(checker.check_canonical_receipt_file(checker.BOM + body + b"\n"), (False, "bom"))


class FixtureMutationTest(unittest.TestCase):
	def setUp(self):
		self._tmp = tempfile.TemporaryDirectory()
		self.fixtures = Path(self._tmp.name) / "fixtures"
		shutil.copytree(FIXTURES, self.fixtures)

	def tearDown(self):
		self._tmp.cleanup()

	def run_checker(self):
		with contextlib.redirect_stdout(io.StringIO()):
			return checker.run_checks(REPO_ROOT, self.fixtures)

	def receipt_payload(self):
		return self.fixtures / "cases.json"

	def mutate_text(self, relative, old, new):
		path = self.fixtures / relative
		text = path.read_text(encoding="utf-8")
		self.assertIn(old, text)
		path.write_text(text.replace(old, new, 1), encoding="utf-8")

	def test_unmodified_fixtures_pass_and_are_not_rewritten(self):
		before = {
			str(path.relative_to(self.fixtures)): checker.sha256_hex(path.read_bytes())
			for path in sorted(self.fixtures.rglob("*")) if path.is_file()
		}
		results = self.run_checker()
		self.assertEqual(results.failed, 0, results.failures[:5])
		after = {
			str(path.relative_to(self.fixtures)): checker.sha256_hex(path.read_bytes())
			for path in sorted(self.fixtures.rglob("*")) if path.is_file()
		}
		self.assertEqual(before, after)

	def test_mutating_example_receipt_fails(self):
		self.mutate_text("examples/ordinary/receipt.json", '"rowCount": 12', '"rowCount": 11')
		results = self.run_checker()
		self.assertGreater(results.failed, 0)

	def test_mutating_expected_metadata_digest_fails(self):
		path = self.fixtures / "examples/ordinary/expected.json"
		expected = json.loads(path.read_text(encoding="utf-8"))
		digest = expected["expectedMetadataSha256"]
		expected["expectedMetadataSha256"] = digest[:-1] + ("0" if digest[-1] != "0" else "1")
		path.write_text(json.dumps(expected, indent=2, sort_keys=True) + "\n", encoding="utf-8")
		results = self.run_checker()
		self.assertGreater(results.failed, 0)

	def test_mutating_expected_canonical_bytes_fails(self):
		path = self.fixtures / "examples/ordinary/expected.json"
		expected = json.loads(path.read_text(encoding="utf-8"))
		raw = bytearray(base64.b64decode(expected["canonicalMetadataPayload"]["base64"]))
		raw[-1] = ord("}") if raw[-1] != ord("}") else ord(" ")
		expected["canonicalMetadataPayload"]["base64"] = base64.b64encode(bytes(raw)).decode("ascii")
		path.write_text(json.dumps(expected, indent=2, sort_keys=True) + "\n", encoding="utf-8")
		results = self.run_checker()
		self.assertGreater(results.failed, 0)

	def test_mutating_canonical_vector_expected_bytes_fails(self):
		path = self.fixtures / "canonicalization/vectors.json"
		vectors = json.loads(path.read_text(encoding="utf-8"))
		entry = next(v for v in vectors["vectors"] if v["id"] == "control-characters")
		raw = bytearray(base64.b64decode(entry["canonicalBytesBase64"]))
		raw[0] = ord("[")
		entry["canonicalBytesBase64"] = base64.b64encode(bytes(raw)).decode("ascii")
		path.write_text(json.dumps(vectors, indent=2, sort_keys=True) + "\n", encoding="utf-8")
		results = self.run_checker()
		self.assertGreater(results.failed, 0)

	def test_mutating_manifest_expected_outcome_fails(self):
		path = self.receipt_payload()
		manifest = json.loads(path.read_text(encoding="utf-8"))
		case = next(c for c in manifest["receiptCases"] if c["id"] == "semantic-missing-node-13")
		case["expected"]["semantic"] = "accepted"
		path.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")
		results = self.run_checker()
		self.assertGreater(results.failed, 0)

	def test_mutating_framing_expected_reason_fails(self):
		path = self.fixtures / "canonicalization/vectors.json"
		vectors = json.loads(path.read_text(encoding="utf-8"))
		vectors["receiptFileFraming"]["vectors"][0]["reason"] = "extra_trailing_lf"
		path.write_text(json.dumps(vectors, indent=2, sort_keys=True) + "\n", encoding="utf-8")
		results = self.run_checker()
		self.assertGreater(results.failed, 0)


if __name__ == "__main__":
	unittest.main()
