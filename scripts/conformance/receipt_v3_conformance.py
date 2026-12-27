#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Independent reference checker for the proposed MAD receipt v3 conformance fixtures.

Run with:
    python3 -I scripts/conformance/receipt_v3_conformance.py
    python3 scripts/conformance/receipt_v3_conformance.py --use-jsonschema

The core byte/canonicalization/digest/schema checks use only the Python standard
library and hashlib.  Expected bytes and digests are fixed reference values read
from the committed fixtures; this tool is read-only and never regenerates or
rewrites expected answers.  ``--use-jsonschema`` (optional) cross-checks the
full Draft 2020-12 schema with an installed ``jsonschema`` package; it is not a
production dependency.

This checks the proposed revision-3 contract and reference semantics only.  It
does not implement or exercise production receipt v3 reading, writing, SQLite
row consumption or MAD headers.  Fixtures that require future R1.0D2-D4
integration are labelled pending enforcement.
"""
from __future__ import annotations

import argparse
import base64
import datetime
import hashlib
import json
import re
import sys
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
DEFAULT_ROOT = SCRIPT_DIR.parents[1]
DEFAULT_FIXTURES = SCRIPT_DIR / "fixtures" / "receipt-v3"

MAX_SAFE_INTEGER = 9007199254740991
BOM = b"\xef\xbb\xbf"
DEFAULT_DOMAIN = "MAD-RECEIPT-METADATA-V3\n"
UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")


class JsonParseError(Exception):
	def __init__(self, reason, message):
		super().__init__(message)
		self.reason = reason


class CanonicalError(Exception):
	def __init__(self, reason, message):
		super().__init__(message)
		self.reason = reason


class JsonNumber:
	__slots__ = ("token",)

	def __init__(self, token):
		self.token = token

	def __repr__(self):
		return f"JsonNumber({self.token!r})"


class StrictJsonParser:
	"""RFC 8259 parser with strict UTF-8, duplicate-key and Unicode rules."""

	def __init__(self, data: bytes):
		self.data = data
		self.index = 0
		self.length = len(data)

	def _error(self, reason, message, index=None):
		where = self.index if index is None else index
		raise JsonParseError(reason, f"{message} at byte {where}")

	def parse(self):
		if self.data.startswith(BOM):
			self._error("bom", "UTF-8 BOM is not permitted", 0)
		try:
			text = self.data.decode("utf-8", "strict")
		except UnicodeDecodeError as exc:
			raise JsonParseError("invalid_utf8", f"invalid UTF-8: {exc}") from None
		self.text = text
		self.index = 0
		self.length = len(text)
		self._skip_whitespace()
		if self.index >= self.length:
			self._error("invalid_json", "empty input")
		value = self._parse_value()
		self._skip_whitespace()
		if self.index != self.length:
			self._error("invalid_json", "trailing content after JSON value")
		return value

	def _skip_whitespace(self):
		while self.index < self.length and self.text[self.index] in " \t\r\n":
			self.index += 1

	def _parse_value(self):
		if self.index >= self.length:
			self._error("invalid_json", "unexpected end of input")
		ch = self.text[self.index]
		if ch == "{":
			return self._parse_object()
		if ch == "[":
			return self._parse_array()
		if ch == '"':
			return self._parse_string()
		if ch == "t" and self.text.startswith("true", self.index):
			self.index += 4
			return True
		if ch == "f" and self.text.startswith("false", self.index):
			self.index += 5
			return False
		if ch == "n" and self.text.startswith("null", self.index):
			self.index += 4
			return None
		if ch == "-" or ch.isdigit():
			return self._parse_number()
		self._error("invalid_json", f"unexpected character {ch!r}")

	def _parse_object(self):
		self.index += 1
		result = {}
		self._skip_whitespace()
		if self.index < self.length and self.text[self.index] == "}":
			self.index += 1
			return result
		while True:
			self._skip_whitespace()
			if self.index >= self.length or self.text[self.index] != '"':
				self._error("invalid_json", "expected object key string")
			key = self._parse_string()
			if key in result:
				self._error("duplicate_key", f"duplicate object key {key!r}")
			self._skip_whitespace()
			if self.index >= self.length or self.text[self.index] != ":":
				self._error("invalid_json", "expected ':' after object key")
			self.index += 1
			self._skip_whitespace()
			result[key] = self._parse_value()
			self._skip_whitespace()
			if self.index >= self.length:
				self._error("invalid_json", "unterminated object")
			if self.text[self.index] == ",":
				self.index += 1
				continue
			if self.text[self.index] == "}":
				self.index += 1
				return result
			self._error("invalid_json", "expected ',' or '}' in object")

	def _parse_array(self):
		self.index += 1
		result = []
		self._skip_whitespace()
		if self.index < self.length and self.text[self.index] == "]":
			self.index += 1
			return result
		while True:
			self._skip_whitespace()
			result.append(self._parse_value())
			self._skip_whitespace()
			if self.index >= self.length:
				self._error("invalid_json", "unterminated array")
			if self.text[self.index] == ",":
				self.index += 1
				continue
			if self.text[self.index] == "]":
				self.index += 1
				return result
			self._error("invalid_json", "expected ',' or ']' in array")

	def _parse_string(self):
		self.index += 1
		out = []
		while self.index < self.length:
			ch = self.text[self.index]
			self.index += 1
			if ch == '"':
				return "".join(out)
			if ord(ch) < 0x20:
				self._error("invalid_json", "unescaped control character in string")
			if ch != "\\":
				out.append(ch)
				continue
			if self.index >= self.length:
				self._error("invalid_json", "unterminated escape")
			esc = self.text[self.index]
			self.index += 1
			if esc == '"':
				out.append('"')
			elif esc == "\\":
				out.append("\\")
			elif esc == "/":
				out.append("/")
			elif esc == "b":
				out.append("\b")
			elif esc == "f":
				out.append("\f")
			elif esc == "n":
				out.append("\n")
			elif esc == "r":
				out.append("\r")
			elif esc == "t":
				out.append("\t")
			elif esc == "u":
				unit = self._parse_hex4()
				if 0xD800 <= unit <= 0xDBFF:
					if not (self.index + 1 < self.length and self.text[self.index:self.index + 2] == "\\u"):
						self._error("invalid_unicode", "unpaired high surrogate escape")
					self.index += 2
					low = self._parse_hex4()
					if not (0xDC00 <= low <= 0xDFFF):
						self._error("invalid_unicode", "high surrogate not followed by low surrogate")
					code_point = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
					out.append(chr(code_point))
				elif 0xDC00 <= unit <= 0xDFFF:
					self._error("invalid_unicode", "unpaired low surrogate escape")
				else:
					out.append(chr(unit))
			else:
				self._error("invalid_json", f"invalid string escape \\{esc}")
		self._error("invalid_json", "unterminated string")

	def _parse_hex4(self):
		if self.index + 4 > self.length:
			self._error("invalid_unicode", "truncated \\u escape")
		digits = self.text[self.index:self.index + 4]
		if not re.fullmatch(r"[0-9A-Fa-f]{4}", digits):
			self._error("invalid_unicode", f"invalid \\u escape {digits!r}")
		self.index += 4
		return int(digits, 16)

	def _parse_number(self):
		start = self.index
		if self.text[self.index] == "-":
			self.index += 1
		if self.index >= self.length:
			self._error("invalid_json", "incomplete number")
		if self.text[self.index] == "0":
			self.index += 1
			if self.index < self.length and self.text[self.index].isdigit():
				self._error("invalid_json", "leading zero in number")
		elif "1" <= self.text[self.index] <= "9":
			while self.index < self.length and self.text[self.index].isdigit():
				self.index += 1
		else:
			self._error("invalid_json", "invalid number digit")
		if self.index < self.length and self.text[self.index] == ".":
			self.index += 1
			if self.index >= self.length or not self.text[self.index].isdigit():
				self._error("invalid_json", "missing digits after decimal point")
			while self.index < self.length and self.text[self.index].isdigit():
				self.index += 1
		if self.index < self.length and self.text[self.index] in "eE":
			self.index += 1
			if self.index < self.length and self.text[self.index] in "+-":
				self.index += 1
			if self.index >= self.length or not self.text[self.index].isdigit():
				self._error("invalid_json", "missing digits in exponent")
			while self.index < self.length and self.text[self.index].isdigit():
				self.index += 1
		return JsonNumber(self.text[start:self.index])


def parse_json_bytes(data: bytes):
	return StrictJsonParser(data).parse()


def _canonical_string(value: str) -> str:
	out = ['"']
	for ch in value:
		cp = ord(ch)
		if 0xD800 <= cp <= 0xDFFF:
			raise CanonicalError("invalid_unicode", "surrogate code point in string")
		if ch == '"':
			out.append('\\"')
		elif ch == "\\":
			out.append("\\\\")
		elif cp == 0x08:
			out.append("\\b")
		elif cp == 0x09:
			out.append("\\t")
		elif cp == 0x0A:
			out.append("\\n")
		elif cp == 0x0C:
			out.append("\\f")
		elif cp == 0x0D:
			out.append("\\r")
		elif cp < 0x20:
			out.append(f"\\u{cp:04x}")
		else:
			out.append(ch)
	out.append('"')
	return "".join(out)


def canonical_number(token: str) -> str:
	if token == "-0" or "." in token or "e" in token or "E" in token:
		raise CanonicalError("number_not_canonical", f"number token {token!r} is not canonical integer form")
	if token.startswith("+"):
		raise CanonicalError("number_not_canonical", f"number token {token!r} has plus sign")
	if token.startswith("-0") and token != "-0":
		raise CanonicalError("number_not_canonical", f"number token {token!r} has leading zero")
	if not re.fullmatch(r"0|-?[1-9][0-9]*", token):
		raise CanonicalError("number_not_canonical", f"number token {token!r} is not canonical integer form")
	value = int(token)
	if abs(value) > MAX_SAFE_INTEGER:
		raise CanonicalError("number_out_of_range", f"integer {token!r} outside JSON-safe range")
	return token


def _canonical_value(value) -> str:
	if value is None or isinstance(value, bool):
		raise CanonicalError("unsupported_value_type", "booleans and nulls are not permitted in v3 metadata")
	if isinstance(value, JsonNumber):
		return canonical_number(value.token)
	if isinstance(value, int):
		return canonical_number(str(value))
	if isinstance(value, str):
		return _canonical_string(value)
	if isinstance(value, list):
		return "[" + ",".join(_canonical_value(item) for item in value) + "]"
	if isinstance(value, dict):
		for key in value:
			if not isinstance(key, str):
				raise CanonicalError("unsupported_value_type", "object key is not a string")
		keys = sorted(value.keys())  # Python str order is Unicode code-point order.
		return "{" + ",".join(_canonical_string(key) + ":" + _canonical_value(value[key]) for key in keys) + "}"
	raise CanonicalError("unsupported_value_type", f"unsupported value type {type(value).__name__}")


def canonical_bytes(value) -> bytes:
	return _canonical_value(value).encode("utf-8")


def plain_values(value):
	"""Convert parser JsonNumber tokens to Python ints, validating canonical numbers."""
	if isinstance(value, JsonNumber):
		token = canonical_number(value.token)
		return int(token)
	if isinstance(value, list):
		return [plain_values(item) for item in value]
	if isinstance(value, dict):
		return {key: plain_values(item) for key, item in value.items()}
	if value is None or isinstance(value, bool):
		raise CanonicalError("unsupported_value_type", "booleans and nulls are not permitted in v3 metadata")
	if isinstance(value, (str, int)):
		return value
	raise CanonicalError("unsupported_value_type", f"unsupported value type {type(value).__name__}")


def sha256_hex(data: bytes) -> str:
	return hashlib.sha256(data).hexdigest()


def canonical_receipt_file_bytes(receipt) -> bytes:
	return canonical_bytes(receipt) + b"\n"


def check_canonical_receipt_file(data: bytes):
	"""Return (ok, reason) for exact canonical serialized receipt file bytes."""
	if data.startswith(BOM):
		return False, "bom"
	try:
		data.decode("utf-8", "strict")
	except UnicodeDecodeError:
		return False, "invalid_utf8"
	if data.endswith(b"\r\n"):
		return False, "crlf_ending"
	if data.endswith(b"\n\n"):
		return False, "extra_trailing_lf"
	if not data.endswith(b"\n"):
		return False, "missing_trailing_lf"
	body = data[:-1]
	try:
		parsed = parse_json_bytes(body)
		normalized = plain_values(parsed)
	except JsonParseError as exc:
		return False, exc.reason
	except CanonicalError as exc:
		return False, exc.reason
	if canonical_bytes(normalized) + b"\n" != data:
		return False, "non_canonical"
	return True, None


# ---------------------------------------------------------------------------
# Compact JSON Schema (draft 2020-12 subset used by MAD_RECEIPT_V3_SCHEMA.json)
# ---------------------------------------------------------------------------
class SchemaValidator:
	def __init__(self, schema):
		self.root = schema
		self.errors = []

	def _resolve_ref(self, ref):
		if not ref.startswith("#/"):
			raise ValueError(f"unsupported $ref {ref!r}")
		target = self.root
		for part in ref[2:].split("/"):
			part = part.replace("~1", "/").replace("~0", "~")
			target = target[part]
		return target

	def _type_matches(self, instance, expected):
		if expected == "object":
			return isinstance(instance, dict)
		if expected == "array":
			return isinstance(instance, list)
		if expected == "string":
			return isinstance(instance, str)
		if expected == "integer":
			return isinstance(instance, int) and not isinstance(instance, bool)
		if expected == "number":
			return isinstance(instance, (int, float)) and not isinstance(instance, bool)
		if expected == "boolean":
			return isinstance(instance, bool)
		if expected == "null":
			return instance is None
		return False

	def _equal(self, a, b):
		if isinstance(a, bool) != isinstance(b, bool):
			return False
		if type(a) is not type(b) and not (
			isinstance(a, (int, float)) and isinstance(b, (int, float))
		):
			return False
		return a == b

	def _unique(self, items):
		seen = set()
		for item in items:
			marker = self._key(item)
			if marker in seen:
				return False
			seen.add(marker)
		return True

	def _key(self, value):
		if isinstance(value, dict):
			return "{" + ",".join(f"{k!r}:{self._key(value[k])}" for k in sorted(value)) + "}"
		if isinstance(value, list):
			return "[" + ",".join(self._key(v) for v in value) + "]"
		return f"{type(value).__name__}:{value!r}"

	def validate(self, instance, schema=None, path="$"):
		if schema is None:
			schema = self.root
		self.errors = []
		self._eval(instance, schema, path)
		return list(self.errors)

	def _eval(self, instance, schema, path):
		# Returns (ok, evaluated_property_set).
		if schema is True or schema is None:
			return True, set()
		if schema is False:
			self.errors.append(f"{path}: rejected by false schema")
			return False, set()
		if isinstance(schema, bool):
			return schema, set()

		start_errors = len(self.errors)
		evaluated = set()

		if "$ref" in schema:
			ok, props = self._eval(instance, self._resolve_ref(schema["$ref"]), path)
			evaluated.update(props)
			if not ok:
				return False, evaluated

		if "allOf" in schema:
			all_ok = True
			for index, subschema in enumerate(schema["allOf"]):
				ok, props = self._eval(instance, subschema, f"{path}.allOf[{index}]")
				evaluated.update(props)
				all_ok = all_ok and ok
			if not all_ok:
				return False, evaluated

		if "oneOf" in schema:
			matches = []
			for index, subschema in enumerate(schema["oneOf"]):
				before = len(self.errors)
				ok, props = self._eval(instance, subschema, f"{path}.oneOf[{index}]")
				if ok:
					del self.errors[before:]
					matches.append(props)
				else:
					del self.errors[before:]
			if len(matches) != 1:
				self.errors.append(f"{path}: oneOf matched {len(matches)} branches")
				return False, evaluated
			evaluated.update(matches[0])

		if "anyOf" in schema:
			matched = False
			for index, subschema in enumerate(schema["anyOf"]):
				before = len(self.errors)
				ok, props = self._eval(instance, subschema, f"{path}.anyOf[{index}]")
				if ok:
					del self.errors[before:]
					evaluated.update(props)
					matched = True
				else:
					del self.errors[before:]
			if not matched:
				self.errors.append(f"{path}: no anyOf branch matched")
				return False, evaluated

		if "not" in schema:
			before = len(self.errors)
			ok, _props = self._eval(instance, schema["not"], f"{path}.not")
			del self.errors[before:]
			if ok:
				self.errors.append(f"{path}: rejected by not")
				return False, evaluated

		if "if" in schema:
			before = len(self.errors)
			if_ok, _if_props = self._eval(instance, schema["if"], f"{path}.if")
			del self.errors[before:]
			if if_ok:
				if "then" in schema:
					then_ok, then_props = self._eval(instance, schema["then"], f"{path}.then")
					evaluated.update(then_props)
					if not then_ok:
						return False, evaluated
			elif "else" in schema:
				else_ok, else_props = self._eval(instance, schema["else"], f"{path}.else")
				evaluated.update(else_props)
				if not else_ok:
					return False, evaluated

		if "const" in schema and not self._equal(instance, schema["const"]):
			self.errors.append(f"{path}: expected const {schema['const']!r}, got {instance!r}")
		if "enum" in schema and not any(self._equal(instance, item) for item in schema["enum"]):
			self.errors.append(f"{path}: {instance!r} not in enum {schema['enum']!r}")

		if "type" in schema:
			expected = schema["type"]
			options = expected if isinstance(expected, list) else [expected]
			if not any(self._type_matches(instance, option) for option in options):
				self.errors.append(f"{path}: type {type(instance).__name__} is not {options}")
				return False, evaluated

		if isinstance(instance, str):
			if "minLength" in schema and len(instance) < schema["minLength"]:
				self.errors.append(f"{path}: string shorter than minLength {schema['minLength']}")
			if "pattern" in schema and re.fullmatch(schema["pattern"], instance) is None:
				self.errors.append(f"{path}: {instance!r} does not match {schema['pattern']}")

		if isinstance(instance, int) and not isinstance(instance, bool):
			if "minimum" in schema and instance < schema["minimum"]:
				self.errors.append(f"{path}: {instance} < minimum {schema['minimum']}")
			if "maximum" in schema and instance > schema["maximum"]:
				self.errors.append(f"{path}: {instance} > maximum {schema['maximum']}")

		if isinstance(instance, list):
			if "minItems" in schema and len(instance) < schema["minItems"]:
				self.errors.append(f"{path}: array shorter than minItems {schema['minItems']}")
			if schema.get("uniqueItems") and not self._unique(instance):
				self.errors.append(f"{path}: array items are not unique")
			if "items" in schema:
				item_schema = schema["items"]
				if isinstance(item_schema, list):
					for index, (item, sub) in enumerate(zip(instance, item_schema)):
						self._eval(item, sub, f"{path}[{index}]")
				else:
					for index, item in enumerate(instance):
						self._eval(item, item_schema, f"{path}[{index}]")
			if "contains" in schema:
				found = False
				for index, item in enumerate(instance):
					before = len(self.errors)
					ok, _props = self._eval(item, schema["contains"], f"{path}[{index}]")
					del self.errors[before:]
					if ok:
						found = True
						break
				if not found:
					self.errors.append(f"{path}: no array item matches contains")

		if isinstance(instance, dict):
			if "propertyNames" in schema:
				for key in instance:
					self._eval(key, schema["propertyNames"], f"{path}<key {key!r}>")
			properties = schema.get("properties", {})
			for key in schema.get("required", []):
				if key not in instance:
					self.errors.append(f"{path}: missing required {key!r}")
			for key, value in instance.items():
				if key in properties:
					self._eval(value, properties[key], f"{path}.{key}")
					evaluated.add(key)
			additional = schema.get("additionalProperties", True)
			if additional is not True:
				for key, value in instance.items():
					if key in properties:
						continue
					if additional is False:
						self.errors.append(f"{path}: unexpected property {key!r}")
					else:
						self._eval(value, additional, f"{path}.{key}")
					evaluated.add(key)
			if "unevaluatedProperties" in schema:
				unevaluated = schema["unevaluatedProperties"]
				for key, value in instance.items():
					if key in evaluated:
						continue
					if unevaluated is False:
						self.errors.append(f"{path}: unevaluated property {key!r}")
					elif unevaluated is not True:
						self._eval(value, unevaluated, f"{path}.{key}")
					evaluated.add(key)

		return len(self.errors) == start_errors, evaluated


# ---------------------------------------------------------------------------
# Optional full jsonschema validation
# ---------------------------------------------------------------------------
def validate_with_jsonschema(instance, schema):
	try:
		from jsonschema import Draft202012Validator
	except ImportError as exc:  # pragma: no cover - environment dependent
		raise RuntimeError("--use-jsonschema requested but the jsonschema package is unavailable") from exc
	validator = Draft202012Validator(schema)
	return sorted(f"{'.'.join(map(str, err.absolute_path)) or '$'}: {err.message}"
				  for err in validator.iter_errors(instance))


# ---------------------------------------------------------------------------
# Reference semantic validation (fixture facts stand in for document/source/
# map/context facts; production enforcement remains pending D2-D4)
# ---------------------------------------------------------------------------
def merge_facts(base, override):
	if not override:
		return base
	if not isinstance(override, dict) or not isinstance(base, dict):
		return override
	merged = dict(base)
	for key, value in override.items():
		if isinstance(value, dict) and isinstance(merged.get(key), dict):
			merged[key] = merge_facts(merged[key], value)
		else:
			merged[key] = value
	return merged


def parse_utc_timestamp(value):
	if not isinstance(value, str):
		return None
	if re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z", value) is None:
		return None
	try:
		return datetime.datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")
	except ValueError:
		return None


def envelope_status(receipt, manifest):
	if not isinstance(receipt, dict):
		return "not_evaluated"
	known_caps = set(manifest["baselineCapabilities"])
	known_types = set(manifest["knownColumnTypes"])
	if receipt.get("version") != 3:
		return "unsupported_publication"
	storage = receipt.get("rowStorage")
	if not isinstance(storage, dict) or storage.get("format") != "mad-sqlite-result" or storage.get("version") != 1:
		return "unsupported_publication"
	if receipt.get("integrityAlgorithm") != "sha-256":
		return "unsupported_publication"
	capabilities = receipt.get("requiredCapabilities")
	if isinstance(capabilities, list):
		if any(isinstance(cap, str) and cap not in known_caps for cap in capabilities):
			return "unsupported_publication"
	entries = [receipt]
	nodes = receipt.get("nodes")
	if isinstance(nodes, dict):
		entries.extend(value for value in nodes.values() if isinstance(value, dict))
	for entry in entries:
		columns = entry.get("columns")
		if isinstance(columns, list):
			for column in columns:
				if isinstance(column, dict) and column.get("type") not in known_types:
					return "unsupported_publication"
	return "supported"


def compute_metadata_digest(receipt, domain_text=DEFAULT_DOMAIN):
	payload = {key: value for key, value in receipt.items() if key != "metadataSha256"}
	payload_bytes = canonical_bytes(payload)
	input_bytes = domain_text.encode("utf-8") + payload_bytes
	return sha256_hex(input_bytes), payload_bytes, input_bytes


def semantic_check(receipt, facts, manifest):
	"""Return (outcome, warning). Outcomes: accepted, accepted_with_warning,
	incomplete_publication, inconsistent_metadata, definition_incompatible,
	context_incompatible, unsupported_publication."""
	warnings = []
	baseline = manifest["baselineCapabilities"]
	capabilities = receipt.get("requiredCapabilities", [])
	if sorted(capabilities) != capabilities or len(set(capabilities)) != len(capabilities):
		return "inconsistent_metadata", None
	if not all(cap in capabilities for cap in baseline):
		return "inconsistent_metadata", None

	published = parse_utc_timestamp(receipt.get("publishedAt"))
	execution = receipt.get("execution", {}) if isinstance(receipt.get("execution"), dict) else {}
	executed = parse_utc_timestamp(execution.get("executedAt"))
	if published is None or executed is None or executed > published:
		return "inconsistent_metadata", None

	declared = bool(facts.get("parameterDeclared", False))
	has_parameter = "parameter" in receipt
	if declared:
		if not has_parameter:
			return "inconsistent_metadata", None
		expected_parameter = facts.get("parameter")
		if expected_parameter is not None:
			parameter = receipt.get("parameter", {})
			if parameter.get("declarationDigest") != expected_parameter.get("declarationDigest"):
				return "inconsistent_metadata", None
			actual_fp = parameter.get("valueFingerprint", {})
			expected_fp = expected_parameter.get("valueFingerprint", {})
			if any(actual_fp.get(key) != expected_fp.get(key)
				   for key in ("scheme", "algorithm", "keyId", "digest")):
				return "inconsistent_metadata", None
	elif has_parameter:
		return "inconsistent_metadata", None

	document_facts = facts.get("currentDocument", {})
	if receipt.get("executionDefinition", {}).get("digest") != document_facts.get("executionDefinitionDigest"):
		return "definition_incompatible", None
	if receipt.get("executionContext", {}).get("binding") != facts.get("executionContextBinding"):
		return "context_incompatible", None

	expected_sources = facts.get("sources", [])
	actual_sources = receipt.get("sources", [])
	if len(actual_sources) != len(expected_sources):
		return "inconsistent_metadata", None
	context_key_id = receipt.get("executionContext", {}).get("keyId")
	for actual, expected in zip(actual_sources, expected_sources):
		if actual.get("driver") != expected.get("driver"):
			return "inconsistent_metadata", None
		actual_identity = actual.get("identity", {})
		expected_identity = expected.get("identity", {})
		if actual_identity.get("keyId") != context_key_id:
			return "inconsistent_metadata", None
		if any(actual_identity.get(key) != expected_identity.get(key)
			   for key in ("scheme", "algorithm", "keyId", "digest")):
			return "inconsistent_metadata", None

	nodes = receipt.get("nodes", {})
	if not isinstance(nodes, dict):
		return "inconsistent_metadata", None
	required_nodes = set(facts.get("executionPlan", {}).get("requiredNodeIdentifiers", []))
	present_nodes = set(nodes.keys())
	if required_nodes - present_nodes:
		return "incomplete_publication", None
	if present_nodes - required_nodes:
		return "inconsistent_metadata", None

	entries = [("root", receipt, "0")] + [(f"node {key}", nodes[key], key) for key in sorted(nodes)]
	seen_generations = set()
	seen_files = set()
	known_encodings = manifest["knownTypeEncodings"]
	for label, entry, expected_qid in entries:
		generation = entry.get("generation")
		if not isinstance(generation, str) or UUID_RE.fullmatch(generation) is None:
			return "inconsistent_metadata", None
		if entry.get("queryIdentifier") != expected_qid:
			return "inconsistent_metadata", None
		if generation in seen_generations:
			return "inconsistent_metadata", None
		seen_generations.add(generation)
		row_file = entry.get("rowFile")
		map_file = entry.get("columnMapFile")
		if row_file != generation + ".maddb" or map_file != generation + ".mdcache":
			return "inconsistent_metadata", None
		if row_file in seen_files or map_file in seen_files:
			return "inconsistent_metadata", None
		seen_files.update((row_file, map_file))
		column_keys = set()
		for column in entry.get("columns", []):
			key = column.get("key")
			if not isinstance(key, str) or key in column_keys:
				return "inconsistent_metadata", None
			column_keys.add(key)
			column_type = column.get("type")
			if column_type in known_encodings:
				if column.get("encoding") != known_encodings[column_type]:
					return "inconsistent_metadata", None
			if "scale" in column and column_type not in ("MADDataTypeDecimal", "MADDataTypeNumber"):
				return "inconsistent_metadata", None

	publication_id = receipt.get("publicationId")
	if publication_id in {receipt.get("generation"), execution.get("id")}:
		return "inconsistent_metadata", None

	map_facts = facts.get("mapFacts", {})
	for label, entry, _qid in entries:
		generation = entry.get("generation")
		facts_entry = map_facts.get(generation)
		if not isinstance(facts_entry, dict):
			return "inconsistent_metadata", None
		marker = facts_entry.get("marker")
		if not isinstance(marker, dict):
			return "inconsistent_metadata", None
		expected_marker = {
			"schema": "mad-publication-map-marker-v1",
			"publicationId": receipt.get("publicationId"),
			"entryGeneration": entry.get("generation"),
			"queryIdentifier": entry.get("queryIdentifier"),
			"receiptVersion": 3,
		}
		if any(marker.get(key) != value for key, value in expected_marker.items()):
			return "inconsistent_metadata", None
		if "columnMapSha256" in facts_entry and (
			facts_entry["columnMapSha256"] != entry.get("integrity", {}).get("columnMapSha256")
			or facts_entry.get("columnMapBytes") != entry.get("integrity", {}).get("columnMapBytes")
		):
			return "inconsistent_metadata", None

	auxiliary_publication = facts.get("auxiliaryStableMapPublicationId")
	if auxiliary_publication and auxiliary_publication != publication_id:
		warnings.append("stale_auxiliary_stable_map")
	current_revision = document_facts.get("documentRevisionSha256")
	if current_revision and current_revision != receipt.get("documentRevisionSha256"):
		warnings.append("presentation_only_revision_difference")

	if warnings:
		return "accepted_with_warning", warnings[0]
	return "accepted", None


# ---------------------------------------------------------------------------
# Checker
# ---------------------------------------------------------------------------
class Results:
	def __init__(self):
		self.passed = 0
		self.failed = 0
		self.failures = []

	def check(self, condition, label, detail=""):
		if condition:
			self.passed += 1
		else:
			self.failed += 1
			message = label if not detail else f"{label}: {detail}"
			self.failures.append(message)
		return bool(condition)


def decode_base64(text, label, results):
	try:
		return base64.b64decode(text, validate=True)
	except Exception as exc:
		results.check(False, f"{label}: invalid base64", str(exc))
		return b""


def check_example(fixtures, manifest, example, validator, results, use_jsonschema, schema, root):
	name = example["id"]
	receipt_path = fixtures / example["receipt"]
	expected_path = fixtures / example["expected"]
	raw_receipt = receipt_path.read_bytes()
	expected = json.loads(expected_path.read_text(encoding="utf-8"))
	try:
		parsed = parse_json_bytes(raw_receipt)
		receipt = plain_values(parsed)
	except (JsonParseError, CanonicalError) as exc:
		results.check(False, f"example {name}: strict parse", f"{exc.reason}: {exc}")
		return
	results.check(True, f"example {name}: strict parse")

	envelope = envelope_status(receipt, manifest)
	results.check(envelope == "supported", f"example {name}: envelope supported", envelope)
	errors = validator.validate(receipt)
	results.check(not errors, f"example {name}: schema valid", "; ".join(errors[:3]))
	if use_jsonschema:
		external_errors = validate_with_jsonschema(receipt, schema)
		results.check(not external_errors, f"example {name}: jsonschema Draft202012 valid",
					  "; ".join(external_errors[:3]))

	payload = {key: value for key, value in receipt.items() if key != "metadataSha256"}
	payload_bytes = canonical_bytes(payload)
	checksum_input = manifest["domainSeparatorUtf8"].encode("utf-8") + payload_bytes
	receipt_file = canonical_receipt_file_bytes(receipt)
	digest = sha256_hex(checksum_input)
	results.check(digest == receipt.get("metadataSha256"),
				  f"example {name}: metadataSha256 matches computed digest",
				  f"{digest} != {receipt.get('metadataSha256')}")
	results.check(digest == expected.get("expectedMetadataSha256"),
				  f"example {name}: expected metadataSha256 fixed value",
				  f"{digest} != {expected.get('expectedMetadataSha256')}")
	results.check(expected.get("domainSeparatorUtf8") == DEFAULT_DOMAIN,
				  f"example {name}: expected domain separator text")
	results.check(expected.get("domainSeparatorHex") == DEFAULT_DOMAIN.encode("utf-8").hex(),
				  f"example {name}: expected domain separator hex")
	results.check(expected.get("domainSeparatorText") == "MAD-RECEIPT-METADATA-V3\\n",
				  f"example {name}: expected domain separator display")

	for section, actual in (
		("canonicalMetadataPayload", payload_bytes),
		("checksumInput", checksum_input),
		("canonicalReceiptFile", receipt_file),
	):
		entry = expected.get(section, {})
		declared_bytes = decode_base64(entry.get("base64", ""), f"example {name}: {section}", results)
		results.check(declared_bytes == actual, f"example {name}: {section} exact bytes")
		results.check(entry.get("length") == len(actual),
					  f"example {name}: {section} byte length", f"{entry.get('length')} != {len(actual)}")
		results.check(entry.get("sha256") == sha256_hex(actual),
					  f"example {name}: {section} SHA-256")
		results.check(sha256_hex(declared_bytes) == sha256_hex(actual),
					  f"example {name}: {section} declared bytes match computed bytes")
	framing_ok, framing_reason = check_canonical_receipt_file(receipt_file)
	results.check(framing_ok, f"example {name}: canonical receipt file framing", str(framing_reason))
	results.check(receipt_file.endswith(b"\n") and not receipt_file.endswith(b"\n\n")
				  and not receipt_file.endswith(b"\r\n") and not receipt_file.startswith(BOM),
				  f"example {name}: exactly one trailing LF and no BOM")
	results.check(checksum_input == DEFAULT_DOMAIN.encode("utf-8") + payload_bytes,
				  f"example {name}: checksum input is domain+LF+payload without trailing newline")
	results.check(not payload_bytes.endswith(b"\n"),
				  f"example {name}: canonical payload has no trailing newline")

	facts = manifest["bundles"][example["bundle"]]
	outcome, _warning = semantic_check(receipt, facts, manifest)
	results.check(outcome == "accepted", f"example {name}: reference semantic accepted", outcome)
	results.check(bool(expected.get("pendingEnforcement")),
				  f"example {name}: pending enforcement documented")
	review = expected.get("description", "")
	results.check("not committed" in review or "pending" in review or "synthetic" in review or "Receipt-level" in review,
				  f"example {name}: explanation identifies pending integration scope", review[:80])


def check_receipt_cases(fixtures, manifest, validator, results, use_jsonschema, schema):
	counts = {}
	for case in manifest["receiptCases"]:
		case_id = case["id"]
		kind = case["expected"].get("semantic")
		counts[kind] = counts.get(kind, 0) + 1
		path = fixtures / case["receipt"]
		data = path.read_bytes()
		actual = {
			"jsonLexical": True,
			"envelope": "not_evaluated",
			"jsonSchema": "not_evaluated",
			"metadataDigest": "not_evaluated",
			"semantic": "not_evaluated",
			"semanticWarning": None,
		}
		try:
			parsed = parse_json_bytes(data)
			receipt = plain_values(parsed)
		except (JsonParseError, CanonicalError) as exc:
			actual["jsonLexical"] = False
			receipt = None
		if actual["jsonLexical"]:
			actual["envelope"] = envelope_status(receipt, manifest)
			errors = validator.validate(receipt)
			schema_ok = not errors
			actual["jsonSchema"] = schema_ok
			if use_jsonschema:
				external_errors = validate_with_jsonschema(receipt, schema)
				results.check((not external_errors) == schema_ok,
							  f"case {case_id}: stdlib and jsonschema agree on schema validity",
							  f"stdlib={schema_ok} jsonschema={not external_errors}")
			if schema_ok and actual["envelope"] == "supported":
				try:
					digest, _payload, _input = compute_metadata_digest(receipt)
					actual["metadataDigest"] = "valid" if receipt.get("metadataSha256") == digest else "invalid"
				except CanonicalError:
					actual["metadataDigest"] = "invalid"
			if schema_ok and actual["envelope"] == "supported" and actual["metadataDigest"] == "valid":
				bundle = manifest["bundles"][case["bundle"]]
				facts = merge_facts(bundle, case.get("factsOverride"))
				outcome, warning = semantic_check(receipt, facts, manifest)
				actual["semantic"] = outcome
				actual["semanticWarning"] = warning
		expected = case["expected"]
		for key in ("jsonLexical", "envelope", "jsonSchema", "metadataDigest"):
			results.check(actual[key] == expected.get(key),
						  f"case {case_id}: {key}", f"actual={actual[key]!r} expected={expected.get(key)!r}")
		if "semantic" in expected:
			results.check(actual["semantic"] == expected["semantic"],
						  f"case {case_id}: semantic",
						  f"actual={actual['semantic']!r} expected={expected['semantic']!r}")
		if "semanticWarning" in expected:
			results.check(actual["semanticWarning"] == expected["semanticWarning"],
						  f"case {case_id}: semanticWarning",
						  f"actual={actual['semanticWarning']!r} expected={expected['semanticWarning']!r}")
		if "metadataSha256" in expected and receipt is not None:
			results.check(receipt.get("metadataSha256") == expected["metadataSha256"],
						  f"case {case_id}: metadataSha256 fixed value")
		results.check(bool(case.get("description")), f"case {case_id}: description present")
	print(f"receipt cases: {len(manifest['receiptCases'])} ({', '.join(f'{k}={v}' for k, v in sorted(counts.items(), key=lambda x: str(x[0])))})")


LEXICAL_FAILURE_REASONS = {"invalid_json", "invalid_utf8", "bom", "duplicate_key", "invalid_unicode"}


def check_canonicalization(fixtures, manifest, results):
	vectors = json.loads((fixtures / manifest["canonicalization"]).read_text(encoding="utf-8"))
	for vector in vectors["vectors"]:
		vector_id = vector["id"]
		expected_canonical = bool(vector["canonical"])
		if expected_canonical:
			results.check(vector["jsonLexical"] is True, f"vector {vector_id}: expected jsonLexical true")
			results.check("reason" not in vector, f"vector {vector_id}: positive vector has no reason")
			expected_bytes = decode_base64(vector["canonicalBytesBase64"], f"vector {vector_id}", results)
			for input_file in vector["inputFiles"]:
				data = (fixtures / input_file).read_bytes()
				try:
					parsed = parse_json_bytes(data)
					canonical = canonical_bytes(plain_values(parsed))
				except (JsonParseError, CanonicalError) as exc:
					results.check(False, f"vector {vector_id}: unexpected rejection", f"{input_file}: {exc.reason}")
					continue
				results.check(canonical == expected_bytes, f"vector {vector_id}: canonical bytes",
							  f"{input_file}: {canonical[:120]!r} != {expected_bytes[:120]!r}")
				results.check(vector["canonicalLength"] == len(canonical),
							  f"vector {vector_id}: canonical length")
				results.check(vector["canonicalSha256"] == sha256_hex(canonical),
							  f"vector {vector_id}: canonical SHA-256")
			continue
		expected_reason = vector["reason"]
		lexical_failure = expected_reason in LEXICAL_FAILURE_REASONS
		results.check(vector["jsonLexical"] == (not lexical_failure),
					  f"vector {vector_id}: expected jsonLexical flag",
					  f"reason={expected_reason!r} jsonLexical={vector['jsonLexical']}")
		for input_file in vector["inputFiles"]:
			data = (fixtures / input_file).read_bytes()
			actual_reason = None
			try:
				parsed = parse_json_bytes(data)
			except JsonParseError as exc:
				actual_reason = exc.reason
			else:
				try:
					canonical_bytes(plain_values(parsed))
				except CanonicalError as exc:
					actual_reason = exc.reason
			results.check(actual_reason == expected_reason, f"vector {vector_id}: rejection reason",
						  f"actual={actual_reason!r} expected={expected_reason!r}")

	framing = vectors["receiptFileFraming"]["vectors"]
	for vector in framing:
		vector_id = vector["id"]
		data = (fixtures / vector["inputFile"]).read_bytes()
		ok, reason = check_canonical_receipt_file(data)
		results.check(ok == vector["expectedCanonicalReceiptFile"],
					  f"framing {vector_id}: expected rejection")
		results.check(reason == vector["reason"], f"framing {vector_id}: reason",
					  f"actual={reason!r} expected={vector['reason']!r}")
	print(f"canonicalization vectors: {len(vectors['vectors'])}; receipt-file framing vectors: {len(framing)}")


def check_integration(fixtures, manifest, results):
	integration = json.loads((fixtures / manifest["integration"]).read_text(encoding="utf-8"))
	scenarios = integration.get("scenarios", [])
	results.check(bool(integration.get("pendingEnforcement")), "integration: pending enforcement documented")
	for scenario in scenarios:
		scenario_id = scenario["id"]
		results.check("future_integration" in scenario.get("layer", ""),
					  f"integration {scenario_id}: labelled future integration")
		bytes_info = scenario.get("bytes")
		if not bytes_info:
			if scenario_id == "coherent-rewrite-boundary":
				expect = scenario.get("expect", {})
				results.check(expect.get("accidentalGuaranteeCovers") is False,
							  f"integration {scenario_id}: accidental guarantee does not cover coherent rewrite")
				results.check(expect.get("authenticityClaimed") is False,
							  f"integration {scenario_id}: no authenticity claim")
				results.check(expect.get("disclosureRequired") is True,
							  f"integration {scenario_id}: disclosure required")
			continue
		original = decode_base64(bytes_info["originalBase64"], f"integration {scenario_id}", results)
		substituted = decode_base64(bytes_info["substitutedBase64"], f"integration {scenario_id}", results)
		results.check(len(original) == bytes_info["originalLength"], f"integration {scenario_id}: original length")
		results.check(len(substituted) == bytes_info["substitutedLength"], f"integration {scenario_id}: substituted length")
		results.check(sha256_hex(original) == bytes_info["originalSha256"],
					  f"integration {scenario_id}: original SHA-256")
		results.check(sha256_hex(substituted) == bytes_info["substitutedSha256"],
					  f"integration {scenario_id}: substituted SHA-256")
		same_length = len(original) == len(substituted)
		digests_differ = bytes_info["originalSha256"] != bytes_info["substitutedSha256"]
		results.check(same_length == bytes_info["sameLength"] and same_length,
					  f"integration {scenario_id}: same-length substitution expectation")
		results.check(digests_differ == bytes_info["digestsDiffer"] and digests_differ,
					  f"integration {scenario_id}: different-digest expectation")
		expect = scenario.get("expect", {})
		matches_original = sha256_hex(original) == bytes_info["originalSha256"] and len(original) == bytes_info["originalLength"]
		matches_substituted = sha256_hex(substituted) == bytes_info["originalSha256"] and len(substituted) == bytes_info["originalLength"]
		results.check(matches_original and not matches_substituted,
					  f"integration {scenario_id}: digest comparison detects substitution")
		results.check(expect.get("contentMatchesReceiptIntegrity") is False,
					  f"integration {scenario_id}: expected mismatch label")
		results.check(expect.get("outcomeCategory") == "content_digest_mismatch",
					  f"integration {scenario_id}: expected category")
		results.check(expect.get("requiresVerifiedResultConsumptionPath") is True,
					  f"integration {scenario_id}: production enforcement marked required")
	print(f"future integration scenarios: {len(scenarios)} (fixture-level digest expectations only; production pending)")


def check_fixture_integrity(fixtures, manifest, results, root):
	schema_path = root / manifest["schema"]["path"]
	results.check(schema_path.is_file(), "schema file exists", str(schema_path))
	if not schema_path.is_file():
		return None
	schema_bytes = schema_path.read_bytes()
	results.check(sha256_hex(schema_bytes) == manifest["schema"]["sha256"],
				  "schema file SHA-256 matches manifest fixed reference",
				  f"{sha256_hex(schema_bytes)} != {manifest['schema']['sha256']}")
	spec_path = root / manifest["specification"]["path"]
	results.check(spec_path.is_file(), "specification file exists", str(spec_path))
	return json.loads(schema_bytes.decode("utf-8"))


def run_checks(root: Path, fixtures: Path, use_jsonschema: bool = False, verbose: bool = False):
	results = Results()
	manifest_path = fixtures / "cases.json"
	if not manifest_path.is_file():
		results.check(False, "manifest exists", str(manifest_path))
		return results
	manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
	results.check(manifest.get("manifestVersion") == 1, "manifest version")
	schema = check_fixture_integrity(fixtures, manifest, results, root)
	if schema is None:
		return results
	validator = SchemaValidator(schema)

	print(f"reference checker: proposed receipt v3 revision-3 conformance fixtures")
	print(f"schema: {manifest['schema']['path']} sha256={manifest['schema']['sha256']}")
	print(f"schema validation mode: stdlib subset{' + jsonschema Draft202012 cross-check' if use_jsonschema else ' (optional --use-jsonschema available)'}")
	for example in manifest["examples"]:
		check_example(fixtures, manifest, example, validator, results, use_jsonschema, schema, root)
		print(f"example {example['id']}: checked")
	check_receipt_cases(fixtures, manifest, validator, results, use_jsonschema, schema)
	check_canonicalization(fixtures, manifest, results)
	check_integration(fixtures, manifest, results)

	print(f"checks passed: {results.passed}")
	print(f"checks failed: {results.failed}")
	if results.failures:
		for failure in results.failures:
			print(f"FAIL {failure}")
		return results
	print("receipt v3 conformance reference checks passed")
	return results


def main(argv=None):
	parser = argparse.ArgumentParser(description=__doc__)
	parser.add_argument("--root", default=str(DEFAULT_ROOT), help="repository root")
	parser.add_argument("--fixtures", default=None, help="fixture directory (default under scripts/conformance)")
	parser.add_argument("--use-jsonschema", action="store_true",
						help="cross-check full Draft 2020-12 validation with an installed jsonschema package")
	parser.add_argument("--verbose", action="store_true", help="verbose output")
	args = parser.parse_args(argv)
	root = Path(args.root).resolve()
	fixtures = Path(args.fixtures).resolve() if args.fixtures else root / "scripts/conformance/fixtures/receipt-v3"
	try:
		results = run_checks(root, fixtures, use_jsonschema=args.use_jsonschema, verbose=args.verbose)
	except RuntimeError as exc:
		print(f"ERROR {exc}", file=sys.stderr)
		return 2
	return 0 if results.failed == 0 and results.passed > 0 else 1


if __name__ == "__main__":
	sys.exit(main())
