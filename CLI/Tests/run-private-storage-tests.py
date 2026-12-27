#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""BUG-083 owner-private result storage process tests.

Every check runs the compiled ``mad`` CLI as a separate process with a
synthetic SQLite fixture.  Expected row values are computed independently in
Python, never by the implementation under test.  On POSIX the tests run under
umask 022, 000 and 077 in isolated subprocesses and inspect actual modes and
owners; Windows ACL details are covered by the native engine tests.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import signal
import sqlite3
import stat
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from decimal import Decimal
from pathlib import Path

PASS = 0
FAIL = 0
POSIX = os.name != "nt"


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {str(detail)[:2000]}")


class Mad:
    def __init__(self, binary: Path):
        self.binary = binary.resolve()
        messages = self.binary.parent / "Resources" / "Messages.json"
        if not messages.is_file():
            candidate = self.binary.parent.parent / "share" / "mad" / "messages" / "Messages.json"
            if candidate.is_file():
                messages = candidate
            else:
                repo = Path(__file__).resolve().parents[2] / "CLI" / "Resources" / "Messages.json"
                messages = repo if repo.is_file() else None
        self.messages = messages

    def env(self, home: Path, extra=None):
        home.mkdir(parents=True, exist_ok=True)
        (home / "tmp").mkdir(exist_ok=True)
        (home / "Library" / "Caches").mkdir(parents=True, exist_ok=True)
        env = dict(os.environ)
        env.update({
            "HOME": str(home), "CFFIXED_USER_HOME": str(home),
            "TMPDIR": str(home / "tmp"), "TMP": str(home / "tmp"), "TEMP": str(home / "tmp"),
            "NO_COLOR": "1", "MAD_LOCALE": "en",
        })
        if not POSIX:
            # GNUstep on Windows derives its user root from the Windows profile
            # variables rather than HOME; point them at the synthetic fixture.
            (home / "GNUstep" / "Library" / "Caches").mkdir(parents=True, exist_ok=True)
            drive, tail = os.path.splitdrive(str(home))
            env.update({
                "USERPROFILE": str(home), "HOMEDRIVE": drive, "HOMEPATH": tail,
                "APPDATA": str(home / "AppData" / "Roaming"),
                "LOCALAPPDATA": str(home / "AppData" / "Local"),
            })
        if self.messages is not None:
            env["MAD_CLI_MESSAGES"] = str(self.messages)
        if extra:
            env.update(extra)
        return env

    def run(self, args, cwd: Path, home: Path, umask=None, extra_env=None,
            timeout: int = 120, input_text: str = ""):
        preexec = None
        if POSIX and umask is not None:
            def preexec():
                os.umask(umask)
        return subprocess.run(
            [str(self.binary), *args], cwd=str(cwd), env=self.env(home, extra_env),
            capture_output=True, text=True, timeout=timeout, input=input_text,
            preexec_fn=preexec)

    def json(self, args, cwd: Path, home: Path, umask=None, extra_env=None, timeout: int = 120):
        proc = self.run([*args, "--json"], cwd, home, umask, extra_env, timeout)
        try:
            payload = json.loads(proc.stdout)
        except Exception:
            payload = {"__raw__": proc.stdout[:1000], "__stderr__": proc.stderr[:500]}
        return proc, payload


ROWS = [
    (1, "North", 4, "100.00", "Alpha"),
    (2, "North", 2, "250.00", "Beta"),
    (3, "South", 7, "75.50", "Café"),
    (4, "South", 1, "40.25", "Délta"),
    (5, "East", 9, "0.00", "Epsilon"),
    (6, "East", 3, "640.10", "Zürich"),
    (7, "West", 5, "12.34", None),
    (8, "West", 8, "99.99", "日本語"),
]


class Fixture:
    def __init__(self, mad: Mad, work: Path, name: str):
        self.mad = mad
        self.case = (work / name).resolve()
        if self.case.exists():
            shutil.rmtree(self.case)
        self.case.mkdir(parents=True)
        self.home = self.case / "home"
        (self.home / "tmp").mkdir(parents=True)
        (self.home / "Library" / "Caches").mkdir(parents=True)
        if not POSIX:
            (self.home / "GNUstep" / "Library" / "Caches").mkdir(parents=True)
        self.source = self.case / "ledger.sqlite3"
        self.doc = self.case / "Doc.mad"
        self.cache: Path | None = None
        self.receipt: dict | None = None

    def make_source(self, rows=ROWS, table="ledger"):
        con = sqlite3.connect(self.source)
        con.execute(f"""
            CREATE TABLE {table}(
                entry_id INTEGER PRIMARY KEY, region TEXT, qty INTEGER,
                amount TEXT MAD_DECIMAL(12,2) NOT NULL, note TEXT);""")
        con.executemany(f"INSERT INTO {table} VALUES (?,?,?,?,?)", rows)
        con.commit()
        con.close()

    def author(self, program=None, source_name="ledger", umask=None):
        if program is None:
            program = (
                f"SELECT l.entry_id AS entry_id, l.region AS region, l.qty AS qty, "
                f"l.amount AS amount, l.note AS note FROM {source_name}.{source_name} AS l "
                f"ORDER BY l.entry_id ASC;\n")
        bindings = {source_name: {"driver": "sqlite3", "file": self.source.name}}
        (self.case / "bindings.json").write_text(json.dumps(bindings))
        (self.case / "program.madql").write_text(program)
        proc = self.mad.run(["sources", "capture", "--bindings", "bindings.json",
                             "--source", source_name, "--out", "schema.json", "--json"],
                            self.case, self.home, umask)
        if proc.returncode != 0:
            raise RuntimeError(f"capture failed: {proc.stdout} {proc.stderr}")
        proc = self.mad.run(["madql", "save", "program.madql", "--bindings", "bindings.json",
                             "--snapshot", "schema.json", "--out", self.doc.name, "--json"],
                            self.case, self.home, umask)
        if proc.returncode != 0:
            raise RuntimeError(f"madql save failed: {proc.stdout} {proc.stderr}")

    def refresh(self, *extra, umask=None, extra_env=None, expect=True):
        proc, payload = self.mad.json(["refresh", self.doc.name, *extra], self.case,
                                      self.home, umask, extra_env)
        if expect and (proc.returncode != 0 or not payload.get("ok")):
            raise RuntimeError(f"refresh failed: {proc.returncode} {proc.stdout} {proc.stderr}")
        return proc, payload

    def locate_cache(self):
        proc, payload = self.mad.json(["inspect", self.doc.name], self.case, self.home)
        cache_path = (payload.get("cache") or {}).get("path") if isinstance(payload, dict) else None
        candidate = Path(cache_path).parent if isinstance(cache_path, str) and cache_path else None
        if candidate is None or not (candidate / "generation.json").is_file():
            raise RuntimeError(f"no modern cache found: {payload} {proc.stdout[:400]}")
        self.cache = candidate
        self.receipt = json.loads((self.cache / "generation.json").read_text())
        return candidate

    def result(self, *extra, umask=None, extra_env=None):
        return self.mad.json(["result", self.doc.name, *extra], self.case, self.home,
                             umask, extra_env)

    def cleanup_cache(self):
        if self.cache is not None and self.cache.exists():
            shutil.rmtree(self.cache, ignore_errors=True)
        self.cache = None


def artifact_files(cache: Path):
    return sorted(p for p in cache.iterdir() if p.is_file() or p.is_symlink())


def check_private_tree(name: str, cache: Path, exact: bool = True, expect_no_pins: bool = True):
    if POSIX:
        st = cache.lstat()
        check(f"{name}: cache namespace is an owner-owned 0700 directory",
              stat.S_ISDIR(st.st_mode) and stat.S_IMODE(st.st_mode) == 0o700
              and st.st_uid == os.geteuid(),
              {"path": str(cache), "mode": oct(stat.S_IMODE(st.st_mode)), "uid": st.st_uid,
               "euid": os.geteuid()})
        bad = []
        for path in artifact_files(cache):
            pst = path.lstat()
            mode = stat.S_IMODE(pst.st_mode)
            if stat.S_ISLNK(pst.st_mode) or (mode & 0o077) != 0 or pst.st_uid != os.geteuid():
                bad.append((path.name, oct(mode), pst.st_uid))
            if exact and "generation.json" in path.name and path.name == "generation.json":
                if mode != 0o600:
                    bad.append((path.name, oct(mode), "not 0600"))
        check(f"{name}: every managed cache file is owner-private (0600)",
              not bad, bad)
        prefixes = (".mad-private-", ".mad-stage-")
        if expect_no_pins:
            prefixes += (".mad-serve-pin-",)
        leftovers = [p.name for p in cache.iterdir() if p.name.startswith(prefixes)]
        label = "no private temporary, staging or live pin files remain" if expect_no_pins else \
                "no private temporary or staging files remain while pinned"
        check(f"{name}: {label}", not leftovers, leftovers)
    else:
        check(f"{name}: cache namespace exists (Windows ACLs in native tests)", cache.is_dir())


def check_parent_unchanged(name: str, parent: Path, before_mode, before_uid):
    if POSIX and parent.exists():
        st = parent.lstat()
        check(f"{name}: independent cache root permissions unchanged",
              stat.S_IMODE(st.st_mode) == before_mode and st.st_uid == before_uid,
              (oct(stat.S_IMODE(st.st_mode)), st.st_uid, oct(before_mode), before_uid))


def record_parent(cache: Path):
    parent = cache.parent
    if POSIX and parent.exists():
        st = parent.lstat()
        return parent, stat.S_IMODE(st.st_mode), st.st_uid
    return parent, None, None


def expected_rows(rows=ROWS, minimum=None):
    selected = [r for r in rows if minimum is None or r[2] >= minimum]
    return [[r[0], r[1], r[2], format(Decimal(r[3]), ".2f"), r[4]] for r in selected]


def expected_composed_rows():
    rows = []
    for order in ComposedFixture.ORDERS:
        matches = [a for a in ComposedFixture.ADJUSTMENTS if a[0] == order[0]]
        if not matches:
            rows.append([order[0], order[1], order[2], order[3], None, None])
        for adjustment in matches:
            rows.append([order[0], order[1], order[2], order[3],
                         format(Decimal(adjustment[1]), ".2f"), adjustment[2]])
    return rows


def result_rows(payload):
    if not isinstance(payload, dict):
        return None
    rows = payload.get("rows")
    if isinstance(rows, list):
        return rows
    result = payload.get("result")
    if isinstance(result, dict) and isinstance(result.get("rows"), list):
        return result["rows"]
    return None


def section_umasks(mad: Mad, work: Path):
    if not POSIX:
        print("SKIP umbrella umask checks outside POSIX")
        return
    for mask in (0o022, 0o000, 0o077):
        f = Fixture(mad, work, f"A-umask-{mask:03o}")
        f.make_source()
        f.author(umask=mask)
        proc, payload = f.refresh(umask=mask)
        check(f"umask {mask:03o}: ordinary refresh publishes",
              proc.returncode == 0 and payload.get("ok") is True
              and (payload.get("available") or {}).get("rowCount") == len(ROWS), payload)
        cache = f.locate_cache()
        parent, mode, uid = record_parent(cache)
        check_private_tree(f"umask {mask:03o}", cache)
        check_parent_unchanged(f"umask {mask:03o}", parent, mode, uid)
        summary_proc, summary = f.result("--summary", umask=mask)
        check(f"umask {mask:03o}: cached read succeeds",
              summary_proc.returncode == 0 and summary.get("ok") is True
              and (summary.get("rowCount") == len(ROWS)), summary)
        f.cleanup_cache()


def section_report_shapes(mad: Mad, work: Path):
    # Ordinary report.
    f = Fixture(mad, work, "B-ordinary")
    f.make_source(); f.author(); f.refresh()
    cache = f.locate_cache()
    parent, mode, uid = record_parent(cache)
    check_private_tree("ordinary", cache)
    proc, payload = f.result(umask=0o022)
    check("ordinary: cached rows available offline",
          proc.returncode == 0 and payload.get("ok") is True
          and result_rows(payload) == expected_rows(), payload)
    st_before = {p.name: (p.read_bytes(), p.stat().st_mtime_ns) for p in artifact_files(cache)}
    proc, summary = f.result("--summary", umask=0o022)
    st_after = {p.name: (p.read_bytes(), p.stat().st_mtime_ns) for p in artifact_files(cache)}
    check("ordinary: read-only cached consumption does not rewrite cache files",
          proc.returncode == 0 and summary.get("ok") is True and st_before == st_after,
          sorted(set(st_before) ^ set(st_after)))
    check_parent_unchanged("ordinary", parent, mode, uid)
    f.cleanup_cache()

    # Zero-row report.
    z = Fixture(mad, work, "B-zero")
    z.make_source(rows=[]); z.author(); z.refresh()
    zcache = z.locate_cache()
    check_private_tree("zero-row", zcache)
    proc, payload = z.result(umask=0o022)
    check("zero-row: publishes and reads an empty result",
          proc.returncode == 0 and payload.get("ok") is True
          and result_rows(payload) == []
          and (z.receipt or {}).get("rowCount") == 0,
          {"result": payload, "receipt": z.receipt})
    z.cleanup_cache()

    # Parameterized report.
    p = Fixture(mad, work, "B-parameterized")
    param_rows = ROWS + [(9, "Param", 991230, "1.00", "secret-row")]
    p.make_source(rows=param_rows)
    program = (
        "PARAMETER minimum INTEGER;\n"
        "SELECT l.entry_id AS entry_id, l.region AS region, l.qty AS qty, "
        "l.amount AS amount, l.note AS note FROM ledger.ledger AS l "
        "WHERE l.qty >= :minimum ORDER BY l.entry_id ASC;\n")
    p.author(program=program)
    secret_value = "991230"
    proc, payload = p.refresh("--param", f"minimum={secret_value}")
    check("parameterized: refresh with parameter publishes",
          proc.returncode == 0 and payload.get("ok") is True, payload)
    pcache = p.locate_cache()
    check_private_tree("parameterized", pcache)
    check("parameterized: receipt is version 2 with keyed fingerprint",
          (p.receipt or {}).get("version") == 2
          and (p.receipt or {}).get("parameterValueFingerprint", {}).get("scheme")
          == "MAD-PARAM-VALUES-V1", p.receipt)
    key = pcache / ".publication-param.key"
    if POSIX:
        check("parameterized: per-cache parameter key is 0600",
              key.is_file() and stat.S_IMODE(key.lstat().st_mode) == 0o600, key)
    leaked = []
    for path in artifact_files(pcache):
        if secret_value.encode() in path.name.encode():
            leaked.append(f"name:{path.name}")
        if path.suffix in (".json", ".mdcache") or path.name == ".publication-param.key":
            data = path.read_bytes()
            if secret_value.encode() in data:
                leaked.append(f"content:{path.name}")
    check("parameterized: plaintext parameter value is not persisted in receipt, map, telemetry or filenames",
          not leaked, leaked)
    proc, payload = p.result("--param", f"minimum={secret_value}", umask=0o022)
    check("parameterized: matching parameter returns only selected rows",
          proc.returncode == 0 and payload.get("ok") is True
          and result_rows(payload) == expected_rows(rows=param_rows, minimum=int(secret_value)),
          {"result": payload, "expected": expected_rows(rows=param_rows, minimum=int(secret_value))})
    proc, payload = p.result("--param", "minimum=4", umask=0o022)
    check("parameterized: mismatched parameter fails closed",
          proc.returncode != 0 and payload.get("ok") is False
          and (payload.get("error") or {}).get("code") == "E_GENERATION", payload)
    if POSIX:
        # Owner policy correction: an inadequately protected existing key is
        # untrusted.  Verified consumption must refuse it without tightening or
        # replacing the key or changing the published result bytes; deliberate
        # restoration of owner-only protection recovers the same identity.
        original_key = key.read_bytes()
        receipt_bytes = (pcache / "generation.json").read_bytes()
        os.chmod(pcache, 0o755)
        os.chmod(key, 0o644)
        proc, payload = p.result("--param", f"minimum={secret_value}", umask=0o022)
        check("parameterized: untrusted parameter key is refused",
              proc.returncode != 0 and payload.get("ok") is False
              and "owner-private" in json.dumps(payload).lower(), payload)
        check("parameterized: untrusted key bytes and mode are preserved",
              stat.S_IMODE(key.lstat().st_mode) == 0o644 and key.read_bytes() == original_key)
        check("parameterized: refusal did not rewrite the receipt or key",
              (pcache / "generation.json").read_bytes() == receipt_bytes)
        os.chmod(key, 0o600)
        proc, payload = p.result("--param", f"minimum={secret_value}", umask=0o022)
        check("parameterized: deliberate key recovery preserves identity and reads the same rows",
              proc.returncode == 0 and payload.get("ok") is True
              and result_rows(payload) == expected_rows(rows=param_rows, minimum=int(secret_value)),
              payload)
    p.cleanup_cache()

    # Composed report.
    c = ComposedFixture(mad, work, "B-composed")
    c.refresh()
    check_private_tree("composed", c.cache)
    proc, payload = c.mad.json(["result", c.doc.name], c.case, c.home, umask=0o022)
    check("composed: root and node results read offline",
          proc.returncode == 0 and payload.get("ok") is True
          and payload.get("rowCount") == len(expected_composed_rows())
          and result_rows(payload) == expected_composed_rows(),
          {"actual": payload, "expected": expected_composed_rows()})
    for node in ("1", "2"):
        node_row = c.cache / c.receipt["nodes"][node]["rowFile"]
        node_map = c.cache / c.receipt["nodes"][node]["columnMapFile"]
        ok = node_row.is_file() and node_map.is_file()
        if POSIX and ok:
            ok = (stat.S_IMODE(node_row.lstat().st_mode) & 0o077) == 0 and \
                 (stat.S_IMODE(node_map.lstat().st_mode) & 0o077) == 0
        check(f"composed: node {node} row database and map are owner-private", ok,
              (str(node_row), str(node_map)))
    c.cleanup_cache()


class ComposedFixture:
    """Two SQLite sources joined by CLI compose; copied minimally from the
    existing result-integrity fixture helper."""

    ORDERS = [
        (1, "Alpha", "North", "120.00", "first"),
        (2, "Beta", "North", "230.50", None),
        (3, "Café", "South", "50.25", "unicode"),
        (4, "Délta", "South", "-10.00", "negative"),
        (5, "Epsilon", "East", "0.00", "zero"),
        (6, "Zürich", "East", "640.10", "single"),
    ]
    ADJUSTMENTS = [
        (1, "-5.00", "discount"), (1, "10.00", "bonus"), (2, "1.50", "rounding"),
        (3, "-1.25", "fee"), (4, "2.00", "correction"), (99, "999.00", "orphan"),
    ]

    def __init__(self, mad: Mad, work: Path, name: str):
        self.mad = mad
        self.case = (work / name).resolve()
        if self.case.exists():
            shutil.rmtree(self.case)
        self.case.mkdir(parents=True)
        self.home = self.case / "home"
        (self.home / "tmp").mkdir(parents=True)
        (self.home / "Library" / "Caches").mkdir(parents=True)
        if not POSIX:
            (self.home / "GNUstep" / "Library" / "Caches").mkdir(parents=True)
        self.doc = self.case / "Composed.mad"
        self.cache = None
        self.receipt = None
        orders = self.case / "orders.sqlite3"
        adjustments = self.case / "adjustments.sqlite3"
        con = sqlite3.connect(orders)
        con.executescript("""CREATE TABLE orders(
            id INTEGER PRIMARY KEY, customer TEXT, region TEXT,
            amount TEXT MAD_DECIMAL(12,2) NOT NULL, note TEXT);""")
        con.executemany("INSERT INTO orders VALUES (?,?,?,?,?)", self.ORDERS)
        con.commit(); con.close()
        con = sqlite3.connect(adjustments)
        con.executescript("""CREATE TABLE adjustments(
            order_id INTEGER, adjustment TEXT MAD_DECIMAL(12,2) NOT NULL, reason TEXT);""")
        con.executemany("INSERT INTO adjustments VALUES (?,?,?)", self.ADJUSTMENTS)
        con.commit(); con.close()
        self._author("orders", "orders", orders.name, "orders.mad",
                     "MADQL 1;\nSOURCE orders;\nQUERY orders ON orders AS\n"
                     "  SELECT o.id, o.customer, o.region, o.amount, o.note FROM orders AS o ORDER BY o.id ASC;\n"
                     "ROOT orders;\n")
        self._author("adjustments", "adjustments", adjustments.name, "adjustments.mad",
                     "MADQL 1;\nSOURCE adjustments;\nQUERY adjustments ON adjustments AS\n"
                     "  SELECT a.order_id, a.adjustment, a.reason FROM adjustments AS a ORDER BY a.order_id ASC;\n"
                     "ROOT adjustments;\n")
        manifest = {
            "version": 1, "inputs": {"orders": "orders.mad", "adjustments": "adjustments.mad"},
            "nodes": [{"name": "joined", "left": "orders", "right": "adjustments", "kind": "left",
                       "on": [{"leftKey": "id", "rightKey": "order_id"}],
                       "outputs": [
                           {"input": "orders", "key": "id", "as": "order_id"},
                           {"input": "orders", "key": "customer", "as": "customer"},
                           {"input": "orders", "key": "region", "as": "region"},
                           {"input": "orders", "key": "amount", "as": "order_amount"},
                           {"input": "adjustments", "key": "adjustment", "as": "adjustment"},
                           {"input": "adjustments", "key": "reason", "as": "reason"}]}],
            "root": "joined"}
        (self.case / "compose.json").write_text(json.dumps(manifest, indent=2))
        for args in (["compose", "check", "compose.json", "--json"],
                     ["compose", "build", "compose.json", "--out", "Composed.mad", "--json"]):
            proc = self.mad.run(args, self.case, self.home)
            if proc.returncode != 0:
                raise RuntimeError(f"{args} failed: {proc.stdout} {proc.stderr}")

    def _author(self, name, source_name, source_file, doc_name, program):
        bindings = {source_name: {"driver": "sqlite3", "file": source_file}}
        (self.case / f"{name}-bindings.json").write_text(json.dumps(bindings))
        (self.case / f"{name}-program.madql").write_text(program)
        for args in (
            ["sources", "capture", "--bindings", f"{name}-bindings.json",
             "--source", source_name, "--out", f"{name}.schema.json", "--json"],
            ["madql", "save", f"{name}-program.madql", "--bindings", f"{name}-bindings.json",
             "--snapshot", f"{name}.schema.json", "--out", doc_name, "--json"],
        ):
            proc = self.mad.run(args, self.case, self.home)
            if proc.returncode != 0:
                raise RuntimeError(f"{args} failed: {proc.stdout} {proc.stderr}")

    def refresh(self):
        proc, payload = self.mad.json(["refresh", self.doc.name], self.case, self.home)
        if proc.returncode != 0 or not payload.get("ok"):
            raise RuntimeError(f"composed refresh failed: {proc.stdout} {proc.stderr}")
        proc, payload = self.mad.json(["inspect", self.doc.name], self.case, self.home)
        candidate = Path((payload.get("cache") or {}).get("path", "")).parent
        if not (candidate / "generation.json").is_file():
            raise RuntimeError(f"no composed cache: {payload}")
        self.cache = candidate
        self.receipt = json.loads((candidate / "generation.json").read_text())

    def cleanup_cache(self):
        if self.cache is not None and self.cache.exists():
            shutil.rmtree(self.cache, ignore_errors=True)
        self.cache = None


def section_existing_namespace(mad: Mad, work: Path):
    f = Fixture(mad, work, "C-existing")
    f.make_source(); f.author(); f.refresh()
    cache = f.locate_cache()
    parent, parent_mode, parent_uid = record_parent(cache)
    generation = f.receipt["generation"]
    published_at = f.receipt["publishedAt"]
    receipt_bytes = (cache / "generation.json").read_bytes()
    row_bytes = (cache / f.receipt["rowFile"]).read_bytes()
    map_bytes = (cache / f.receipt["columnMapFile"]).read_bytes()
    unrelated = cache / "unrelated-notes.txt"
    unrelated.write_bytes(b"keep unrelated bytes\n")
    if POSIX:
        os.chmod(cache, 0o755)
        for path in (cache / "generation.json", cache / f.receipt["rowFile"],
                     cache / f.receipt["columnMapFile"], cache / "publication-format.json",
                     cache / f"{generation}.telemetry.json", cache / f"{cache.name}.mdcache",
                     unrelated):
            if path.exists():
                os.chmod(path, 0o644)
        check("existing namespace fixture is permissive before repair",
              stat.S_IMODE(cache.lstat().st_mode) == 0o755
              and stat.S_IMODE((cache / "generation.json").lstat().st_mode) == 0o644)
    # Remove the source so the read must stay offline.
    f.source.rename(f.case / "ledger.moved.sqlite3")
    proc, payload = f.result("--summary")
    check("existing permissive owner namespace: cached read succeeds after safe tightening",
          proc.returncode == 0 and payload.get("ok") is True
          and payload.get("rowCount") == len(ROWS), payload)
    if POSIX:
        check("existing permissive namespace: directory tightened to 0700",
              stat.S_IMODE(cache.lstat().st_mode) == 0o700,
              oct(stat.S_IMODE(cache.lstat().st_mode)))
        tightened = []
        for path in (cache / "generation.json", cache / f.receipt["rowFile"],
                     cache / f.receipt["columnMapFile"], cache / "publication-format.json",
                     cache / f"{generation}.telemetry.json", cache / f"{cache.name}.mdcache"):
            if path.exists():
                mode = stat.S_IMODE(path.lstat().st_mode)
                if (mode & 0o077) != 0:
                    tightened.append((path.name, oct(mode)))
        check("existing permissive namespace: managed artifacts tightened",
              not tightened, tightened)
        check("existing namespace: unrelated file and its mode preserved",
              unrelated.read_bytes() == b"keep unrelated bytes\n"
              and stat.S_IMODE(unrelated.lstat().st_mode) == 0o644,
              (unrelated.read_bytes(), oct(stat.S_IMODE(unrelated.lstat().st_mode))))
    check("existing namespace: read did not delete, rewrite or republish the result",
          (cache / "generation.json").read_bytes() == receipt_bytes
          and (cache / f.receipt["rowFile"]).read_bytes() == row_bytes
          and (cache / f.receipt["columnMapFile"]).read_bytes() == map_bytes
          and json.loads((cache / "generation.json").read_text())["publishedAt"] == published_at
          and json.loads((cache / "generation.json").read_text())["generation"] == generation,
          "cache bytes or identity changed")
    check_parent_unchanged("existing namespace", parent, parent_mode, parent_uid)
    f.cleanup_cache()


def section_refusals(mad: Mad, work: Path):
    # Symlinked cache namespace: refused without touching the target.
    f = Fixture(mad, work, "D-symlink")
    f.make_source(); f.author(); f.refresh()
    cache = f.locate_cache()
    target = cache.parent / f"{cache.name}-target-{uuid.uuid4().hex}"
    cache.rename(target)
    baseline = {p.name: (p.read_bytes(), p.lstat().st_mode)
                for p in artifact_files(target)}
    linked = False
    if POSIX:
        cache.symlink_to(target, target_is_directory=True)
        linked = True
    else:
        print("SKIP symlink namespace scenario on this platform (native tests cover reparse points)")
    if linked:
        proc, payload = f.result("--summary")
        check("symlinked namespace: cached read refused with structured error",
              proc.returncode != 0 and payload.get("ok") is False
              and payload.get("error") is not None, payload)
        proc2, payload2 = f.refresh(expect=False)
        check("symlinked namespace: refresh refused with structured error",
              proc2.returncode != 0 and payload2.get("ok") is False
              and payload2.get("error") is not None, payload2)
        after = {p.name: (p.read_bytes(), p.lstat().st_mode)
                 for p in artifact_files(target)}
        check("symlinked namespace: target files and modes unchanged",
              after == baseline, {"before": sorted(baseline), "after": sorted(after)})
        check("symlinked namespace: link is still a symbolic link",
              cache.is_symlink() and cache.resolve() == target.resolve())
        cache.unlink()
    f.cache = None
    if target.exists():
        shutil.rmtree(target, ignore_errors=True)

    # Regular file at the namespace path.
    g = Fixture(mad, work, "D-unexpected-file")
    g.make_source(); g.author(); g.refresh()
    gcache = g.locate_cache()
    preserved = gcache.parent / f"{gcache.name}-preserved-{uuid.uuid4().hex}"
    gcache.rename(preserved)
    sentinel = gcache
    sentinel.write_bytes(b"unexpected file at namespace path\n")
    if POSIX:
        os.chmod(sentinel, 0o644)
    try:
        proc, payload = g.result("--summary")
        check("unexpected file at namespace path: read refused with structured error",
              proc.returncode != 0 and payload.get("ok") is False
              and payload.get("error") is not None, payload)
        proc2, payload2 = g.refresh(expect=False)
        check("unexpected file at namespace path: refresh refused with structured error",
              proc2.returncode != 0 and payload2.get("ok") is False
              and payload2.get("error") is not None, payload2)
        check("unexpected file at namespace path: file bytes and mode preserved",
              sentinel.read_bytes() == b"unexpected file at namespace path\n"
              and (not POSIX or stat.S_IMODE(sentinel.lstat().st_mode) == 0o644))
    finally:
        if sentinel.is_file() or sentinel.is_symlink():
            sentinel.unlink()
        if preserved.exists():
            shutil.rmtree(preserved, ignore_errors=True)
        g.cache = None

    # Owner mismatch / immutable namespace that cannot safely be repaired.
    h = Fixture(mad, work, "D-unrepairable")
    h.make_source(); h.author(); h.refresh()
    hcache = h.locate_cache()
    if POSIX:
        os.chmod(hcache, 0o755)
        for path in artifact_files(hcache):
            if path.is_file() and not path.is_symlink():
                os.chmod(path, 0o644)
    files_before = {p.name: p.read_bytes() for p in artifact_files(hcache)}
    mode_before = stat.S_IMODE(hcache.lstat().st_mode) if POSIX else None
    immutable = False
    owner_changed = False
    if POSIX:
        try:
            if os.geteuid() == 0:
                os.chown(hcache, 65534, 65534)
                owner_changed = True
            elif hasattr(os, "chflags"):
                os.chflags(hcache, stat.UF_IMMUTABLE)
                immutable = True
        except OSError as exc:
            print(f"note: could not construct unrepairable namespace fixture: {exc}")
    if owner_changed or immutable:
        try:
            proc, payload = h.result("--summary")
            check("unrepairable namespace: read refused with structured error",
                  proc.returncode != 0 and payload.get("ok") is False
                  and payload.get("error") is not None, payload)
            proc2, payload2 = h.refresh(expect=False)
            check("unrepairable namespace: refresh refused with structured error",
                  proc2.returncode != 0 and payload2.get("ok") is False
                  and payload2.get("error") is not None, payload2)
            mode_after = stat.S_IMODE(hcache.lstat().st_mode)
            check("unrepairable namespace: directory mode and files preserved",
                  mode_after == mode_before
                  and {p.name: p.read_bytes() for p in artifact_files(hcache)} == files_before
                  and (h.doc).is_file() and (h.source).is_file(),
                  (oct(mode_before), oct(mode_after)))
        finally:
            if immutable:
                try:
                    os.chflags(hcache, 0)
                except OSError:
                    pass
            if owner_changed:
                try:
                    os.chown(hcache, os.geteuid(), os.getegid())
                except OSError:
                    pass
    else:
        print("note: owner-mismatch namespace scenario unavailable on this platform/account; native tests cover it")
    h.cleanup_cache()


def section_refresh_failure_and_concurrency(mad: Mad, work: Path):
    f = Fixture(mad, work, "E-refresh")
    f.make_source(); f.author(); f.refresh()
    cache = f.locate_cache()
    first_generation = f.receipt["generation"]
    proc, payload = f.refresh()
    check("repeated refresh publishes a new generation",
          proc.returncode == 0 and payload.get("ok") is True
          and payload["available"]["generation"] != first_generation, payload)
    f.locate_cache()
    check_private_tree("after repeated refresh", cache)
    current_after_two = (cache / "generation.json").read_bytes()
    rows_after_two = (cache / f.receipt["rowFile"]).read_bytes()
    stable_map_after_two = (cache / f"{cache.name}.mdcache").read_bytes()

    proc, payload = f.refresh(extra_env={"MAD_CLI_TEST_FAIL_RECEIPT": "1"}, expect=False)
    check("failed publication: refresh reports failure",
          proc.returncode != 0 and payload.get("ok") is False
          and payload.get("error") is not None, payload)
    proc2, summary = f.result("--summary")
    check("failed publication: previous healthy result remains readable and unchanged",
          proc2.returncode == 0 and summary.get("ok") is True
          and summary.get("rowCount") == len(ROWS)
          and (cache / "generation.json").read_bytes() == current_after_two
          and (cache / f.receipt["rowFile"]).read_bytes() == rows_after_two
          and (cache / f"{cache.name}.mdcache").read_bytes() == stable_map_after_two,
          {"summary": summary, "original": payload})
    check_private_tree("after failed publication", cache)

    proc, payload = f.refresh()
    check("refresh after a failed publication publishes normally",
          proc.returncode == 0 and payload.get("ok") is True, payload)
    f.locate_cache()
    check_private_tree("after recovery refresh", cache)
    proc, payload = f.refresh(extra_env={"MAD_CLI_TEST_FAIL_RETAINED_MAP": "1"}, expect=False)
    check("injected retained-map failure reports failure",
          proc.returncode != 0 and payload.get("ok") is False, payload)
    proc2, summary = f.result("--summary")
    check("retained-map failure leaves the previous healthy publication readable",
          proc2.returncode == 0 and summary.get("ok") is True
          and summary.get("rowCount") == len(ROWS), summary)
    check_private_tree("after retained-map failure", cache)

    # Concurrent readers and publishers.
    c = Fixture(mad, work, "E-concurrent")
    c.make_source(); c.author(); c.refresh()
    ccache = c.locate_cache()
    errors = []
    stop = threading.Event()

    def reader_loop():
        while not stop.is_set():
            try:
                proc, payload = c.result("--summary")
                if proc.returncode != 0 or payload.get("ok") is not True:
                    errors.append(("reader", proc.returncode, payload))
            except Exception as exc:  # noqa: BLE001
                errors.append(("reader-exception", str(exc)))

    def publisher_loop(index):
        try:
            proc, payload = c.refresh()
            if proc.returncode != 0 or payload.get("ok") is not True:
                errors.append(("publisher", index, proc.returncode, payload))
        except Exception as exc:  # noqa: BLE001
            errors.append(("publisher-exception", index, str(exc)))

    readers = [threading.Thread(target=reader_loop) for _ in range(3)]
    for t in readers:
        t.start()
    publishers = [threading.Thread(target=publisher_loop, args=(i,)) for i in range(3)]
    for t in publishers:
        t.start()
    for t in publishers:
        t.join(timeout=120)
    stop.set()
    for t in readers:
        t.join(timeout=30)
    check("concurrent cached reads and refreshes finish without errors",
          not errors, errors)
    c.locate_cache()
    check_private_tree("after concurrent readers and publishers", ccache)
    check("concurrent operations leave a readable publication",
          c.result("--summary")[0].returncode == 0)
    c.cleanup_cache()
    f.cleanup_cache()


def section_export_and_layout(mad: Mad, work: Path):
    f = Fixture(mad, work, "F-export")
    f.make_source(); f.author(); f.refresh()
    cache = f.locate_cache()
    destination_dir = f.case / "exports"
    destination_dir.mkdir()
    if POSIX:
        os.chmod(destination_dir, 0o755)
    destination = destination_dir / "report.csv"
    proc = f.mad.run(["export", f.doc.name, "--cached", "--format", "csv",
                      "--out", str(destination)], f.case, f.home, umask=0o022)
    expected_csv = ["entry_id,region,qty,amount,note"] + [
        ",".join("" if value is None else str(value) for value in
                 [r[0], r[1], r[2], format(Decimal(r[3]), ".2f"), r[4]])
        for r in ROWS]
    actual_csv = destination.read_text(encoding="utf-8").splitlines() if destination.is_file() else []
    check("explicit export succeeds with the expected independent rows",
          proc.returncode == 0 and destination.is_file() and actual_csv == expected_csv,
          {"returncode": proc.returncode, "actual": actual_csv, "expected": expected_csv,
           "stdout": proc.stdout[:200], "stderr": proc.stderr[:300]})
    if POSIX:
        check("explicit export destination directory permissions unchanged",
              stat.S_IMODE(destination_dir.lstat().st_mode) == 0o755,
              oct(stat.S_IMODE(destination_dir.lstat().st_mode)))
    # Derived layout rendering / cached reuse smoke.
    html_dest = destination_dir / "report.html"
    for attempt in range(2):
        proc = f.mad.run(["export", f.doc.name, "--cached", "--format", "html",
                          "--deterministic", "--out", str(html_dest)],
                         f.case, f.home, umask=0o022)
        check(f"derived layout render/reuse attempt {attempt + 1} succeeds",
              proc.returncode == 0 and html_dest.is_file() and html_dest.stat().st_size > 0,
              (proc.returncode, proc.stdout[:200], proc.stderr[:300]))
    if POSIX:
        layouts = list(cache.glob("*.madac"))
        bad_layouts = [p.name for p in layouts
                       if (stat.S_IMODE(p.lstat().st_mode) & 0o077) != 0]
        check("derived layout artifacts in the cache namespace are owner-private",
              not bad_layouts, bad_layouts)
        leftovers = [p.name for p in (f.case / "home" / "tmp").iterdir()
                     if p.name.startswith("mad-report-")]
        check("operation layout scratch directories are cleaned up",
              not leftovers, leftovers)
    check_private_tree("after exports", cache)
    f.cleanup_cache()


def section_serve_private_storage(mad: Mad, work: Path):
    f = Fixture(mad, work, "G-serve")
    f.make_source(); f.author(); f.refresh()
    cache = f.locate_cache()
    proc = subprocess.Popen([str(mad.binary), "serve"], cwd=str(f.case),
                            env=mad.env(f.home), stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
    try:
        def request(method, params):
            request.next_id += 1
            proc.stdin.write(json.dumps({"id": request.next_id, "method": method,
                                         "params": params}) + "\n")
            proc.stdin.flush()
            line = proc.stdout.readline()
            if not line:
                raise RuntimeError(proc.stderr.read())
            return json.loads(line)
        request.next_id = 0
        opened = request("open", {"path": str(f.doc)})
        handle = (opened.get("result") or {}).get("handle")
        summary = request("node-result", {"handle": handle, "summary": True})
        check("serve: opens and reads privately stored result",
              opened.get("ok") is True and summary.get("ok") is True
              and (summary.get("result") or {}).get("rowCount") == len(ROWS),
              (opened, summary))
        check_private_tree("serve while pinned", cache, expect_no_pins=False)
        pins = [p for p in cache.iterdir() if p.name.startswith(".mad-serve-pin-")]
        check("serve: pins created while a result is opened are owner-private",
              len(pins) >= 1 and (not POSIX or all(
                  (stat.S_IMODE(p.lstat().st_mode) & 0o077) == 0 for p in pins)),
              [p.name for p in pins])
        request.next_id += 1
        proc.stdin.write(json.dumps({"id": request.next_id, "method": "shutdown", "params": {}}) + "\n")
        proc.stdin.flush()
        proc.stdout.readline()
        proc.wait(timeout=15)
        leftovers = [p.name for p in cache.iterdir()
                     if p.name.startswith((".mad-serve-pin-", ".mad-private-", ".mad-stage-"))]
        check("serve: clean shutdown releases pins and leaves no staging files",
              not leftovers, leftovers)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=10)
    f.cleanup_cache()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", default=os.environ.get("MAD_BIN") or
                        str(Path(__file__).resolve().parents[2] / "Mac/build/mad-cli/mad"))
    parser.add_argument("--work", default=None)
    args = parser.parse_args()
    mad = Mad(Path(args.mad))
    if not mad.binary.is_file():
        print(f"missing mad CLI: {mad.binary}", file=sys.stderr)
        return 2
    work = Path(args.work).resolve() if args.work else Path(tempfile.mkdtemp(
        prefix="mad-private-" if POSIX else "mp-"))
    work.mkdir(parents=True, exist_ok=True)
    section_umasks(mad, work)
    section_report_shapes(mad, work)
    section_existing_namespace(mad, work)
    section_refusals(mad, work)
    section_refresh_failure_and_concurrency(mad, work)
    section_export_and_layout(mad, work)
    section_serve_private_storage(mad, work)
    print(f"\n{PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
