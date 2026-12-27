#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage R1.0B result-schema validation and verification-state acceptance tests.

Synthetic SQLite fixtures only.  Every command is a separate compiled ``mad``
process (plus ``mad serve`` sessions) in an isolated HOME/cache namespace, and
expected values are computed independently in Python (decimal, sqlite3,
plistlib), never by the implementation under test.

Coverage:
  A  healthy ordinary publication, verification states, legacy label, edge values
  B  logical column-map validation (duplicate identity, invalid type/precision)
  C  C4-03b/C4-03c wrong kind and scale metadata, receipt-only mismatch control
  D  receipt/map/table agreement on wrong logical type (document cross-check)
  E  SQLite schema: missing/extra/reordered column, missing table, declared type
  F  view substitution, incompatible storage class and lazy row conversion
  G  grouped/aggregate rendered report (pagination, suppression, zero rows,
     late row/group-key failures, destination preservation)
  H  composed root/node selection, schema/scale/cell corruption, reviewed
     generation export, pins, offline reads and post-failure recovery
  I  R1.0A row-count/corrupt-file regression controls
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import plistlib
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
from decimal import Decimal
from pathlib import Path

PASS = 0
FAIL = 0

ROWS = [
    (1001, "North", "Alpha", 5, "1250.00", "first"),
    (1002, "North", "Café", -2, "-40.25", None),
    (1003, "North", "日本", 0, "100.00", "unicode"),
    (1004, "North", "", 10, "500.00", "swap-a"),
    (1005, "South", "Zürich", 3, "250.00", "adjust-a"),
    (1006, "South", "ÄÖÜ", -1, "350.00", "adjust-b"),
    (1007, "South", "beta", 7, "0.00", "zero"),
    (1008, "South", None, 4, "1234.56", "null-label"),
    (1009, "East", "Alpha", 2, "75.50", "repeated"),
    (1010, "East", "Café", -3, "-75.50", "neg"),
    (1011, "East", "日本", 1, "1000.00", "late"),
    (1012, "West", "", 6, "640.10", "final"),
]
COLUMNS = ["entry_id", "region", "label", "qty", "amount", "note"]
PROGRAM = (
    "MADQL 1;\nSOURCE ledger;\nQUERY ledger ON ledger AS\n"
    "  SELECT l.entry_id, l.region, l.label, l.qty, l.amount, l.note "
    "FROM ledger AS l ORDER BY l.entry_id ASC;\nROOT ledger;\n"
)
SENTINEL = b"existing destination sentinel\n"


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {str(detail)[:1500]}")


def expected_rows(rows=None):
    src = rows if rows is not None else ROWS
    result = sorted((dict(zip(COLUMNS, r)) for r in src), key=lambda r: r["entry_id"])
    for row in result:
        if row["amount"] is not None:
            row["amount"] = format(Decimal(str(row["amount"])), ".2f")
    return result


def expected_json_rows(rows=None):
    return [[r["amount"], r["entry_id"], r["label"], r["note"], r["qty"], r["region"]]
            for r in expected_rows(rows)]


def expected_csv(rows=None) -> bytes:
    def field(value):
        text = "" if value is None else str(value)
        if any(ch in text for ch in ',"\r\n'):
            return '"' + text.replace('"', '""') + '"'
        return text
    keys = ['"ledger0"."amount"', '"ledger0"."entry_id"', '"ledger0"."label"',
            '"ledger0"."note"', '"ledger0"."qty"', '"ledger0"."region"']
    lines = [",".join(field(k) for k in keys)]
    for r in expected_rows(rows):
        lines.append(",".join(field(v) for v in
                              (r["amount"], r["entry_id"], r["label"], r["note"], r["qty"], r["region"])))
    return ("\r\n".join(lines) + "\r\n").encode("utf-8")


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

    def env(self, home: Path):
        home.mkdir(parents=True, exist_ok=True)
        (home / "tmp").mkdir(exist_ok=True)
        (home / "Library" / "Caches").mkdir(parents=True, exist_ok=True)
        env = dict(os.environ)
        env.update({
            "HOME": str(home), "CFFIXED_USER_HOME": str(home),
            "TMPDIR": str(home / "tmp"), "TMP": str(home / "tmp"), "TEMP": str(home / "tmp"),
            "NO_COLOR": "1", "MAD_LOCALE": "en",
        })
        if self.messages is not None:
            env["MAD_CLI_MESSAGES"] = str(self.messages)
        return env

    def run(self, args, cwd: Path, home: Path, timeout: int = 120):
        return subprocess.run([str(self.binary), *args], cwd=str(cwd), env=self.env(home),
                              input="", capture_output=True, text=True, timeout=timeout)

    def json(self, args, cwd: Path, home: Path, timeout: int = 120):
        proc = self.run([*args, "--json"], cwd, home, timeout)
        try:
            payload = json.loads(proc.stdout)
        except Exception:
            payload = {"__raw__": proc.stdout[:800], "__stderr__": proc.stderr[:400]}
        return proc, payload


def table_name(rowdb: Path):
    con = sqlite3.connect(f"file:{rowdb}?mode=ro", uri=True)
    try:
        row = con.execute(
            "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' LIMIT 1").fetchone()
        return row[0] if row else None
    finally:
        con.close()


def raw_exec(rowdb: Path, sql, params=()):
    con = sqlite3.connect(str(rowdb))
    try:
        con.text_factory = bytes
        con.create_collation("LSASC", lambda a, b: (a > b) - (a < b))
        con.create_collation("MAD_DECIMAL", lambda a, b: (a > b) - (a < b))
        if params:
            con.execute(sql, params)
            con.commit()
        else:
            con.executescript(sql)
    finally:
        con.close()


def rebuild_table(rowdb: Path, new_columns):
    table = table_name(rowdb)
    con = sqlite3.connect(f"file:{rowdb}?mode=ro", uri=True)
    existing = [r[1] for r in con.execute(f'PRAGMA table_info("{table}")')]
    rows = con.execute(f'SELECT rowid, * FROM "{table}" ORDER BY rowid').fetchall()
    con.close()
    con = sqlite3.connect(str(rowdb))
    con.execute('DROP TABLE IF EXISTS "rebuilt_result"')
    cols_sql = ", ".join(f'"{name}" {decl}' for name, decl in new_columns)
    con.execute(f'CREATE TABLE "rebuilt_result" ({cols_sql})')
    names = [n for n, _ in new_columns]
    index = {name: i for i, name in enumerate(existing)}
    payload = [[row[0]] + [row[index[name] + 1] for name in names] for row in rows]
    select_cols = ", ".join(f'"{n}"' for n in names)
    placeholders = ", ".join("?" for _ in names)
    con.executemany(
        f'INSERT INTO "rebuilt_result" (rowid, {select_cols}) VALUES (?, {placeholders})', payload)
    con.execute(f'DROP TABLE "{table}"')
    con.execute(f'ALTER TABLE "rebuilt_result" RENAME TO "{table}"')
    con.commit()
    con.close()


def summary_view(proc, payload):
    err = payload.get("error") if isinstance(payload, dict) else None
    return {
        "exit": proc.returncode,
        "ok": payload.get("ok") if isinstance(payload, dict) else None,
        "code": (err or {}).get("code") if isinstance(err, dict) else None,
        "message": ((err or {}).get("message") if isinstance(err, dict) else None) or "",
        "rowCount": payload.get("rowCount") if isinstance(payload, dict) else None,
        "verification": payload.get("verification") if isinstance(payload, dict) else None,
        "rows": payload.get("rows") if isinstance(payload, dict) else None,
        "generation": payload.get("generation") if isinstance(payload, dict) else None,
    }


def inspect_view(proc, payload):
    cache = payload.get("cache") if isinstance(payload, dict) else None
    if not isinstance(cache, dict):
        cache = {}
    return {
        "exit": proc.returncode,
        "ok": payload.get("ok") if isinstance(payload, dict) else None,
        "available": cache.get("available"),
        "rowCount": cache.get("rowCount"),
        "detail": cache.get("detail"),
        "verification": cache.get("verification"),
        "generation": cache.get("generation"),
    }


def has_verification(value, structure, rows):
    return isinstance(value, dict) and value == {
        "structure": structure, "rows": rows, "content": "not-checked"}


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
        self.source = self.case / "ledger.sqlite3"
        self.doc = self.case / "Doc.mad"
        self.cache = None
        self.receipt = None

    def make_source(self, rows=ROWS, schema=None):
        sql = schema or """
            CREATE TABLE ledger(
                entry_id INTEGER PRIMARY KEY, region TEXT, label TEXT, qty INTEGER,
                amount TEXT MAD_DECIMAL(12,2) NOT NULL, note TEXT);
        """
        con = sqlite3.connect(self.source)
        con.executescript(sql)
        if rows is not None:
            con.executemany("INSERT INTO ledger VALUES (?,?,?,?,?,?)", rows)
        con.commit()
        con.close()

    def author(self, program=PROGRAM, source_name="ledger"):
        bindings = {source_name: {"driver": "sqlite3", "file": self.source.name}}
        (self.case / "bindings.json").write_text(json.dumps(bindings), encoding="utf-8")
        (self.case / "program.madql").write_text(program, encoding="utf-8")
        proc = self.run(["sources", "capture", "--bindings", "bindings.json",
                         "--source", source_name, "--out", "schema.json", "--json"])
        if proc.returncode != 0:
            raise RuntimeError(f"capture failed: {proc.stdout} {proc.stderr}")
        proc = self.run(["madql", "save", "program.madql", "--bindings", "bindings.json",
                         "--snapshot", "schema.json", "--out", self.doc.name, "--json"])
        if proc.returncode != 0:
            raise RuntimeError(f"madql save failed: {proc.stdout} {proc.stderr}")

    def refresh(self):
        proc, payload = self.json(["refresh", self.doc.name])
        if proc.returncode != 0 or not payload.get("ok"):
            raise RuntimeError(f"refresh failed: {proc.stdout} {proc.stderr}")
        self.locate_cache()
        return payload

    def locate_cache(self):
        proc, inspected = self.json(["inspect", self.doc.name])
        cache_path = (inspected.get("cache") or {}).get("path") if isinstance(inspected, dict) else None
        if isinstance(cache_path, str) and cache_path:
            candidate = Path(cache_path).parent
            if (candidate / "generation.json").is_file():
                self.cache = candidate
                self.receipt = json.loads((candidate / "generation.json").read_text(encoding="utf-8"))
                return
        receipts = list(self.home.rglob("generation.json"))
        if not receipts:
            raise RuntimeError(f"no cache found (inspect: {inspected})")
        self.cache = receipts[0].parent
        self.receipt = json.loads((self.cache / "generation.json").read_text(encoding="utf-8"))

    @property
    def rowdb(self):
        return self.cache / self.receipt["rowFile"]

    @property
    def retained_map(self):
        return self.cache / self.receipt["columnMapFile"]

    @property
    def stable_map(self):
        path = self.cache / f"{self.cache.name}.mdcache"
        if path.exists():
            return path
        candidates = [p for p in self.cache.glob("*.mdcache") if p.name != self.receipt["columnMapFile"]]
        return candidates[0]

    def map_columns(self, path=None):
        path = path or self.retained_map
        with path.open("rb") as handle:
            plist = plistlib.load(handle)
        return plist, {plist["columns"][key]["identifier"]: key for key in plist["columnKeys"]}

    def mutate_both_maps(self, fn):
        paths = [self.retained_map]
        if self.stable_map.exists() and self.stable_map.resolve() != self.retained_map.resolve():
            paths.append(self.stable_map)
        for path in paths:
            with path.open("rb") as handle:
                data = plistlib.load(handle)
            fn(data)
            with path.open("wb") as handle:
                plistlib.dump(data, handle, fmt=plistlib.FMT_BINARY)

    def mutate_map_entry(self, fragment, fn, legacy_only=False):
        def apply(path):
            with path.open("rb") as handle:
                data = plistlib.load(handle)
            for key in data["columnKeys"]:
                column = data["columns"][key]
                if fragment in (column.get("identifier") or ""):
                    fn(column)
            with path.open("wb") as handle:
                plistlib.dump(data, handle, fmt=plistlib.FMT_BINARY)
        if legacy_only:
            apply(self.stable_map)
        else:
            apply(self.retained_map)
            if self.stable_map.exists() and self.stable_map != self.retained_map:
                apply(self.stable_map)

    def mutate_receipt_type(self, fragment, type_name, encoding):
        def fn(receipt):
            for column in receipt["columns"]:
                if fragment in (column.get("key") or ""):
                    column["type"] = type_name
                    column["encoding"] = encoding
        self.mutate_receipt(fn)

    def mutate_receipt(self, fn):
        data = json.loads((self.cache / "generation.json").read_text(encoding="utf-8"))
        fn(data)
        (self.cache / "generation.json").write_text(json.dumps(data, separators=(",", ":")), encoding="utf-8")
        self.receipt = data

    def strip_modern_metadata(self):
        for path in (self.cache / "generation.json", self.cache / "publication-format.json",
                     self.cache / self.receipt["columnMapFile"],
                     self.cache / (self.receipt["generation"] + ".telemetry.json")):
            path.unlink(missing_ok=True)

    def run(self, args, timeout=120):
        return self.mad.run(args, self.case, self.home, timeout)

    def json(self, args, timeout=120):
        return self.mad.json(args, self.case, self.home, timeout)

    def result(self, args=None):
        proc, payload = self.json(["result", self.doc.name, *(args or [])])
        return summary_view(proc, payload)

    def inspect(self):
        return inspect_view(*self.json(["inspect", self.doc.name]))

    def fresh_destination(self, name="sentinel.out"):
        dest = self.case / name
        dest.write_bytes(SENTINEL)
        return dest


def build_fixture(mad: Mad, work: Path, name: str, mutate=None):
    fixture = Fixture(mad, work, name)
    fixture.make_source()
    fixture.author()
    fixture.refresh()
    if mutate is not None:
        mutate(fixture)
    return fixture


def run_export(fixture: Fixture, fmt: str, name=None):
    dest = fixture.fresh_destination(name or f"export-{fmt}.out")
    proc = fixture.run(["export", fixture.doc.name, "--cached", "--format", fmt, "--out", str(dest)])
    after = dest.read_bytes()
    staging = [p.name for p in fixture.case.iterdir() if p.name.startswith(".mad-export-")]
    return {
        "exit": proc.returncode, "sentinel_preserved": after == SENTINEL,
        "bytes": len(after), "bytes_raw": after, "stderr": proc.stderr[:400], "staging": staging,
    }


def assert_refused_everywhere(mad: Mad, f: Fixture, label: str, expected_code="E_GENERATION"):
    result = f.result()
    check(f"{label}: result refused", result["exit"] == 4 and result["ok"] is False
          and result["code"] == expected_code and result["rowCount"] is None, result)
    summary = f.result(["--summary"])
    check(f"{label}: summary refused", summary["exit"] == 4 and summary["ok"] is False
          and summary["code"] == expected_code and summary["rowCount"] is None, summary)
    inspected = f.inspect()
    check(f"{label}: inspect unavailable with invalid state", inspected["exit"] == 0
          and inspected["ok"] is True and inspected["available"] is False
          and inspected["rowCount"] is None
          and has_verification(inspected["verification"], "invalid", "not-read"), inspected)
    for fmt in ("csv", "json", "html", "html-flow", "pdf", "json-report", "text"):
        obs = run_export(f, fmt)
        check(f"{label}: {fmt} export refused and sentinel preserved",
              obs["exit"] in (4, 5) and obs["sentinel_preserved"] and not obs["staging"], obs)
    with ServeSession(f) as serve:
        opened = serve.open(f.doc)
        handle = (opened.get("result") or {}).get("handle")
        node_summary = serve.node_result(handle, summary=True)
        node_full = serve.node_result(handle)
        dest = f.fresh_destination(f"serve-{label}.out")
        export = serve.export(handle, path=dest)
        check(f"{label}: serve summary and full refused",
              opened.get("ok") is True and node_summary.get("ok") is False and node_full.get("ok") is False
              and node_summary.get("error") is not None and node_full.get("error") is not None,
              {"open": opened.get("ok"), "summary": node_summary, "full": node_full})
        check(f"{label}: serve export refused and sentinel preserved",
              export.get("ok") is False and dest.read_bytes() == SENTINEL, export)


class ServeSession:
    def __init__(self, fixture):
        self.fixture = fixture
        self.proc = None
        self.next_id = 1
        self.stderr_lines = []

    def _drain_stderr(self):
        try:
            for line in self.proc.stderr:
                self.stderr_lines.append(line)
                if len(self.stderr_lines) > 200:
                    del self.stderr_lines[:100]
        except Exception:
            pass

    def __enter__(self):
        env = self.fixture.mad.env(self.fixture.home)
        self.proc = subprocess.Popen(
            [str(self.fixture.mad.binary), "serve"], cwd=str(self.fixture.case), env=env,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
        threading.Thread(target=self._drain_stderr, daemon=True).start()
        return self

    def __exit__(self, *exc):
        try:
            if self.proc is not None and self.proc.poll() is None:
                self.proc.stdin.write(json.dumps({"id": self.next_id, "method": "shutdown", "params": {}}) + "\n")
                self.proc.stdin.flush()
                self.proc.stdout.readline()
                self.proc.wait(timeout=10)
        except Exception:
            pass
        finally:
            if self.proc is not None and self.proc.poll() is None:
                self.proc.kill()
                self.proc.wait(timeout=5)

    def request(self, method, params):
        msg_id = self.next_id
        self.next_id += 1
        self.proc.stdin.write(json.dumps({"id": msg_id, "method": method, "params": params}) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            return {"__empty__": "".join(self.stderr_lines)[:500]}
        try:
            return json.loads(line)
        except Exception:
            return {"__raw__": line[:500]}

    def open(self, path):
        return self.request("open", {"path": str(path)})

    def node_result(self, handle, query=None, summary=False, exact=False):
        params = {"handle": handle, "summary": summary}
        if query is not None:
            params["query"] = query
        if exact:
            params["exact"] = True
        return self.request("node-result", params)

    def export(self, handle, fmt="csv", query=None, generation=None, path=None):
        params = {"handle": handle, "format": fmt}
        if query is not None:
            params["query"] = query
        if generation is not None:
            params["generation"] = generation
        if path is not None:
            params["path"] = str(path)
        return self.request("export", params)


def section_healthy(mad: Mad, work: Path):
    f = build_fixture(mad, work, "A-healthy")
    result = f.result()
    check("A healthy rows match independent reference", result["exit"] == 0
          and result["rows"] == expected_json_rows(), str(result["rows"])[:300])
    summary = f.result(["--summary"])
    check("A healthy summary rowCount and verification state",
          summary["exit"] == 0 and summary["rowCount"] == 12
          and has_verification(summary["verification"], "verified", "not-read"), summary)
    insp = f.inspect()
    check("A healthy inspect available with verification state",
          insp["available"] is True and insp["rowCount"] == 12
          and has_verification(insp["verification"], "verified", "not-read"), insp)
    csv_out = f.case / "result.csv"
    proc = f.run(["result", f.doc.name, "--format", "csv", "--out", str(csv_out)])
    check("A result CSV matches independent oracle", proc.returncode == 0
          and csv_out.read_bytes() == expected_csv(), csv_out.read_bytes()[:200] if csv_out.exists() else proc.stderr)
    export_csv = run_export(f, "csv")
    check("A cached CSV export matches independent oracle",
          export_csv["exit"] == 0 and export_csv["bytes_raw"] == expected_csv(), export_csv["stderr"])
    for fmt in ("json", "html", "html-flow", "pdf", "json-report", "text"):
        obs = run_export(f, fmt)
        check(f"A healthy {fmt} export succeeds", obs["exit"] == 0
              and not obs["sentinel_preserved"] and obs["bytes"] > 0, obs["stderr"])
    exact_dest = f.case / "exact.json"
    proc = f.run(["export", f.doc.name, "--cached", "--format", "json", "--exact", "--out", str(exact_dest)])
    exact = json.loads(exact_dest.read_text(encoding="utf-8")) if exact_dest.exists() else {}
    short = [row[:2] + [row[3], row[4]] for row in expected_json_rows()]
    check("A exact JSON preserves strings, NULLs, integers and exact decimals",
          proc.returncode == 0 and exact.get("format") == "mad.report/2"
          and len(exact.get("rows", [])) == 12
          and exact["rows"][0]['"ledger0"."amount"'] == "1250.00"
          and exact["rows"][1]['"ledger0"."amount"'] == "-40.25"
          and exact["rows"][1]['"ledger0"."note"'] is None
          and exact["rows"][0]['"ledger0"."entry_id"'] == 1001 and len(short) == 12,
          str(exact.get("rows", [])[:2])[:500])
    with ServeSession(f) as serve:
        opened = serve.open(f.doc)
        handle = (opened.get("result") or {}).get("handle")
        full = serve.node_result(handle)
        meta = serve.node_result(handle, summary=True)
        res = full.get("result") or {}
        check("A serve full result reads rows with honest verification state",
              opened.get("ok") is True and full.get("ok") is True and res.get("rowCount") == 12
              and has_verification(res.get("verification"), "verified", "read")
              and len(res.get("rows", [])) == 12, full)
        meta_res = meta.get("result") or {}
        check("A serve summary reports metadata-only verification state",
              meta.get("ok") is True and meta_res.get("rowCount") == 12
              and has_verification(meta_res.get("verification"), "verified", "not-read"), meta)
        exported = serve.export(handle, generation=f.receipt["generation"])
        check("A serve reviewed export returns published bytes",
              exported.get("ok") is True
              and (exported.get("result") or {}).get("generation") == f.receipt["generation"], exported)

    # Healthy legacy compatibility cache remains usable and is labelled legacy.
    legacy = build_fixture(mad, work, "A-legacy-healthy", mutate=lambda x: x.strip_modern_metadata())
    legacy_summary = legacy.result(["--summary"])
    legacy_inspect = legacy.inspect()
    legacy_full = legacy.result()
    check("A stripped healthy cache is readable and labelled legacy",
          legacy_full["exit"] == 0 and legacy_full["rows"] == expected_json_rows()
          and has_verification(legacy_summary["verification"], "legacy", "not-read")
          and has_verification(legacy_inspect["verification"], "legacy", "not-read")
          and legacy_inspect["available"] is True, {"summary": legacy_summary, "inspect": legacy_inspect})
    with ServeSession(legacy) as serve:
        opened = serve.open(legacy.doc)
        handle = (opened.get("result") or {}).get("handle")
        meta = serve.node_result(handle, summary=True)
        full = serve.node_result(handle)
        check("A legacy serve summary is legacy/not-read and full is legacy/read",
              has_verification((meta.get("result") or {}).get("verification"), "legacy", "not-read")
              and has_verification((full.get("result") or {}).get("verification"), "legacy", "read"),
              {"meta": meta, "full": full})

    # Healthy edge values: zero rows, all-NULL column, mixed Number, exact edges.
    zero = Fixture(mad, work, "A-zero-rows")
    zero.make_source(rows=[])
    zero.author(); zero.refresh()
    zr = zero.result()
    zs = zero.result(["--summary"])
    zi = zero.inspect()
    check("A zero-row result, summary and inspect are healthy",
          zr["exit"] == 0 and zr["rowCount"] == 0 and zr["rows"] == []
          and zs["rowCount"] == 0 and has_verification(zs["verification"], "verified", "not-read")
          and zi["available"] is True and zi["rowCount"] == 0, {"result": zr, "inspect": zi})
    for fmt in ("csv", "html", "html-flow", "pdf", "json-report"):
        obs = run_export(zero, fmt)
        check(f"A zero-row {fmt} export succeeds", obs["exit"] == 0 and obs["bytes"] > 0, obs["stderr"])
    nulls = Fixture(mad, work, "A-all-null")
    nulls.make_source(rows=[(r[0], r[1], r[2], r[3], r[4], None) for r in ROWS])
    nulls.author(); nulls.refresh()
    nr = nulls.result()
    nrows = expected_json_rows([(r[0], r[1], r[2], r[3], r[4], None) for r in ROWS])
    check("A all-NULL column values stay SQL NULL", nr["exit"] == 0 and nr["rows"] == nrows, str(nr["rows"])[:200])
    mixed = Fixture(mad, work, "A-mixed-number")
    con = sqlite3.connect(mixed.source)
    con.execute("CREATE TABLE ledger(id INTEGER PRIMARY KEY, metric NUMERIC, label TEXT)")
    con.executemany("INSERT INTO ledger VALUES (?,?,?)",
                    [(1, 5, "int"), (2, 1.5, "real"), (3, None, "null"), (4, -2, "neg")])
    con.commit(); con.close()
    mixed.author(program=(
        "MADQL 1;\nSOURCE ledger;\nQUERY ledger ON ledger AS\n"
        "  SELECT n.id, n.metric, n.label FROM ledger AS n ORDER BY n.id ASC;\nROOT ledger;\n"))
    mixed.refresh()
    mixed_proc, mixed_payload = mixed.json(["result", mixed.doc.name])
    mixed_cols = [c["key"].rsplit(".", 1)[-1].strip('"') for c in mixed_payload.get("columns", [])]
    mixed_rows = [dict(zip(mixed_cols, row)) for row in mixed_payload.get("rows", [])]
    check("A mixed Number column keeps INTEGER, REAL and NULL values",
          mixed_proc.returncode == 0 and [r["metric"] for r in mixed_rows] == ["5", "1.5", None, "-2"]
          and [r["id"] for r in mixed_rows] == [1, 2, 3, 4],
          str(mixed_rows)[:300])
    edges = Fixture(mad, work, "A-exact-edges")
    con = sqlite3.connect(edges.source)
    con.execute("""CREATE TABLE ledger(
        entry_id INTEGER PRIMARY KEY, region TEXT, label TEXT, qty INTEGER,
        amount TEXT MAD_DECIMAL(38,6) NOT NULL, note TEXT, payload BLOB)""")
    edge_rows = [
        (1, "North", "Café", 1, "-99999999999999999999999999999999.123456", "A\x00B", b"\x00\x01\xff"),
        (2, "North", "", 0, "99999999999999999999999999999999.999999", "", b""),
        (3, "South", "日本", -3, "0.000001", None, None),
        (4, "South", None, 4, "-0.000001", "line1\nline2", b"abc"),
    ]
    con.executemany("INSERT INTO ledger VALUES (?,?,?,?,?,?,?)", edge_rows)
    con.commit(); con.close()
    edges.author(program=(
        "MADQL 1;\nSOURCE ledger;\nQUERY ledger ON ledger AS\n"
        "  SELECT l.entry_id, l.region, l.label, l.qty, l.amount, l.note, l.payload "
        "FROM ledger AS l ORDER BY l.entry_id ASC;\nROOT ledger;\n"))
    edges.refresh()
    edge_proc, edge_payload = edges.json(["result", edges.doc.name])
    edge_cols = [c["key"].rsplit(".", 1)[-1].strip('"') for c in edge_payload.get("columns", [])]
    edge_rows = [dict(zip(edge_cols, row)) for row in edge_payload.get("rows", [])]
    def b64(data):
        return base64.b64encode(data).decode("ascii") if data is not None else None
    check("A exact edge decimals, embedded NUL, Unicode, empty text and binary survive",
          edge_proc.returncode == 0 and len(edge_rows) == 4
          and edge_rows[0]["amount"] == "-99999999999999999999999999999999.123456"
          and edge_rows[0]["note"] == "A\u0000B" and edge_rows[0]["label"] == "Café"
          and edge_rows[0]["payload"] == b64(b"\x00\x01\xff")
          and edge_rows[1]["label"] == "" and edge_rows[1]["note"] == ""
          and edge_rows[1]["payload"] == b64(b"")
          and edge_rows[2]["label"] == "日本" and edge_rows[2]["note"] is None
          and edge_rows[2]["payload"] is None and edge_rows[2]["amount"] == "0.000001"
          and edge_rows[3]["amount"] == "-0.000001" and edge_rows[3]["note"] == "line1\nline2"
          and edge_rows[3]["payload"] == b64(b"abc"), str(edge_rows)[:500])


def section_schema(mad: Mad, work: Path):
    # B: legacy logical map validation.
    for name in ("B-duplicate-identity", "B-invalid-type"):
        def mutate(f, name=name):
            f.strip_modern_metadata()
            path = f.stable_map
            with path.open("rb") as handle:
                data = plistlib.load(handle)
            if name == "B-duplicate-identity":
                first, second = data["columnKeys"][:2]
                data["columns"][second]["identifier"] = data["columns"][first]["identifier"]
            else:
                for key in data["columnKeys"]:
                    column = data["columns"][key]
                    if "amount" in (column.get("identifier") or ""):
                        column["type"] = 999
            with path.open("wb") as handle:
                plistlib.dump(data, handle, fmt=plistlib.FMT_BINARY)
        f = build_fixture(mad, work, name, mutate=mutate)
        assert_refused_everywhere(mad, f, name)

    # C: C4-03b wrong kind on both map and receipt while cells stay decimal.
    def c4_03b(f):
        f.mutate_map_entry("amount", lambda c: c.__setitem__("type", 8))
        f.mutate_receipt_type("amount", "MADDataTypeInteger", "number")
    f = build_fixture(mad, work, "C-c4-03b", mutate=c4_03b)
    assert_refused_everywhere(mad, f, "C4-03b")
    check("C4-03b refuses through physical declared type",
          "declared as 'TEXT MAD_DECIMAL'" in f.result()["message"], f.result())

    # C: C4-03c map precision 2 -> 0, receipt records no scale.
    f = build_fixture(mad, work, "C-c4-03c", mutate=lambda x: x.mutate_map_entry(
        "amount", lambda c: c.__setitem__("dataPercision", 0)))
    assert_refused_everywhere(mad, f, "C4-03c")
    check("C4-03c refusal names scale 0 vs 2",
          "records scale 0" in f.result()["message"] and "declares scale 2" in f.result()["message"],
          f.result())

    # C control: receipt-only type mismatch is refused.
    f = build_fixture(mad, work, "C-receipt-only", mutate=lambda x: x.mutate_receipt_type(
        "amount", "MADDataTypeInteger", "number"))
    assert_refused_everywhere(mad, f, "receipt-only type mismatch")

    # D: receipt, map and physical table agree on wrong logical type; document
    # definition independently declares Decimal.
    def all_wrong(f):
        f.mutate_map_entry("amount", lambda c: c.__setitem__("type", 8))
        f.mutate_receipt_type("amount", "MADDataTypeInteger", "number")
        _, amount_key = f.map_columns()[1], next(
            key for key in f.map_columns()[1].values() if "amount" in key or True)
        plist, by_id = f.map_columns()
        amount_key = next(key for ident, key in by_id.items() if "amount" in (ident or ""))
        table = table_name(f.rowdb)
        con = sqlite3.connect(f"file:{f.rowdb}?mode=ro", uri=True)
        info = [(r[1], r[2]) for r in con.execute(f'PRAGMA table_info("{table}")')]
        con.close()
        info = [(n, "INTEGER" if n == amount_key else d) for n, d in info]
        rebuild_table(f.rowdb, info)
    f = build_fixture(mad, work, "D-all-wrong-type", mutate=all_wrong)
    assert_refused_everywhere(mad, f, "all-layer wrong logical type")
    check("D refusal names recorded and declared logical types",
          "MADDataTypeInteger" in f.result()["message"] and "MADDataTypeDecimal" in f.result()["message"],
          f.result())

    # E/F: schema deviations and physical storage.
    def missing_column(f):
        plist, by_id = f.map_columns()
        key = next(k for ident, k in by_id.items() if "amount" in (ident or ""))
        raw_exec(f.rowdb, f'ALTER TABLE "{table_name(f.rowdb)}" DROP COLUMN "{key}"')
    f = build_fixture(mad, work, "E-missing-column", mutate=missing_column)
    assert_refused_everywhere(mad, f, "missing column")

    f = build_fixture(mad, work, "E-unexpected-column", mutate=lambda x: raw_exec(
        x.rowdb, f'ALTER TABLE "{table_name(x.rowdb)}" ADD COLUMN extra TEXT'))
    assert_refused_everywhere(mad, f, "unexpected column")

    def wrong_order(f):
        table = table_name(f.rowdb)
        con = sqlite3.connect(f"file:{f.rowdb}?mode=ro", uri=True)
        info = [(r[1], r[2]) for r in con.execute(f'PRAGMA table_info("{table}")')]
        con.close()
        info.reverse()
        rebuild_table(f.rowdb, info)
    f = build_fixture(mad, work, "E-wrong-order", mutate=wrong_order)
    assert_refused_everywhere(mad, f, "wrong column order")

    f = build_fixture(mad, work, "E-missing-table", mutate=lambda x: raw_exec(
        x.rowdb, f'DROP TABLE "{table_name(x.rowdb)}"'))
    assert_refused_everywhere(mad, f, "missing table", expected_code="E_GENERATION")

    def declared_real(f):
        plist, by_id = f.map_columns()
        amount_key = next(key for ident, key in by_id.items() if "amount" in (ident or ""))
        table = table_name(f.rowdb)
        con = sqlite3.connect(f"file:{f.rowdb}?mode=ro", uri=True)
        info = [(r[1], r[2]) for r in con.execute(f'PRAGMA table_info("{table}")')]
        con.close()
        rebuild_table(f.rowdb, [(n, "REAL" if n == amount_key else d) for n, d in info])
    f = build_fixture(mad, work, "E-declared-real", mutate=declared_real)
    assert_refused_everywhere(mad, f, "declared type contradiction")

    def view_substitution(f):
        table = table_name(f.rowdb)
        raw_exec(f.rowdb, f'ALTER TABLE "{table}" RENAME TO base_result; '
                          f'CREATE VIEW "{table}" AS SELECT * FROM base_result;')
    f = build_fixture(mad, work, "F-view-substitution", mutate=view_substitution)
    assert_refused_everywhere(mad, f, "view substitution")
    check("F view refusal identifies non-table object",
          "not an ordinary table" in f.result()["message"], f.result())

    # F: incompatible cell storage class: metadata is structurally valid but row
    # conversion fails; summary/inspect never claim rows were read.
    def cell_blob(f):
        _, by_id = f.map_columns()
        key = next(k for ident, k in by_id.items() if "amount" in (ident or ""))
        raw_exec(f.rowdb, f'UPDATE "{table_name(f.rowdb)}" SET "{key}" = X\'0102\' WHERE rowid = 1')
    f = build_fixture(mad, work, "F-cell-blob", mutate=cell_blob)
    summary = f.result(["--summary"])
    insp = f.inspect()
    full = f.result()
    early = f.result(["--limit", "2"])
    healthy_late = f.result(["--offset", "1", "--limit", "2"])
    check("F cell storage mismatch: metadata verified but rows not read",
          summary["exit"] == 0 and summary["rowCount"] == 12
          and has_verification(summary["verification"], "verified", "not-read")
          and insp["available"] is True and insp["rowCount"] == 12
          and has_verification(insp["verification"], "verified", "not-read"),
          {"summary": summary, "inspect": insp})
    check("F cell storage mismatch: full and containing slice fail E_OUTPUT; later slice succeeds",
          full["exit"] == 5 and full["code"] == "E_OUTPUT"
          and early["exit"] == 5 and early["code"] == "E_OUTPUT"
          and healthy_late["exit"] == 0 and len(healthy_late["rows"]) == 2,
          {"full": full, "early": early, "late": healthy_late})
    for fmt in ("csv", "json", "html", "html-flow", "pdf", "json-report", "text"):
        obs = run_export(f, fmt)
        check(f"F cell storage mismatch: {fmt} refuses preserving sentinel",
              obs["exit"] == 5 and obs["sentinel_preserved"], obs["stderr"])
    with ServeSession(f) as serve:
        opened = serve.open(f.doc)
        handle = (opened.get("result") or {}).get("handle")
        meta = serve.node_result(handle, summary=True)
        rows = serve.node_result(handle)
        dest = f.fresh_destination("serve-cell-blob.out")
        exp = serve.export(handle, path=dest)
        check("F serve summary verified/not-read, full and export refused",
              has_verification((meta.get("result") or {}).get("verification"), "verified", "not-read")
              and rows.get("ok") is False and exp.get("ok") is False and dest.read_bytes() == SENTINEL,
              {"meta": meta, "rows": rows, "export": exp})

    # F: lazy invalid UTF-8 in the last row.
    def invalid_utf8(f):
        _, by_id = f.map_columns()
        key = by_id['"ledger0"."label"']
        raw_exec(f.rowdb, f'UPDATE "{table_name(f.rowdb)}" SET "{key}" = CAST(X\'FF\' AS TEXT) WHERE rowid = 10')
    f = build_fixture(mad, work, "F-lazy-invalid-utf8", mutate=invalid_utf8)
    summary = f.result(["--summary"])
    early = f.result(["--limit", "3"])
    late = f.result(["--offset", "9", "--limit", "3"])
    cache_files = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                   for p in sorted(f.cache.iterdir()) if p.is_file() and p.name != ".publication.lock"}
    offline = f.case / "ledger.offline"
    f.source.rename(offline)
    failed_full = f.result()
    cache_after = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                   for p in sorted(f.cache.iterdir()) if p.is_file() and p.name != ".publication.lock"}
    check("F lazy invalid UTF-8: metadata verified/not-read, early slice succeeds",
          summary["exit"] == 0 and has_verification(summary["verification"], "verified", "not-read")
          and early["exit"] == 0 and len(early["rows"]) == 3, {"summary": summary, "early": early})
    check("F lazy invalid UTF-8: late/full reads refuse E_OUTPUT without source contact",
          late["exit"] == 5 and late["code"] == "E_OUTPUT"
          and failed_full["exit"] == 5 and failed_full["code"] == "E_OUTPUT"
          and not f.source.exists() and cache_files == cache_after,
          {"late": late, "full": failed_full, "source": f.source.exists()})
    for fmt in ("csv", "json", "html", "html-flow", "pdf", "json-report", "text"):
        obs = run_export(f, fmt)
        check(f"F lazy invalid UTF-8: {fmt} refuses preserving sentinel",
              obs["exit"] == 5 and obs["sentinel_preserved"], obs["stderr"])
    offline.rename(f.source)


def section_physical(mad: Mad, work: Path):
    """Physical SQLite row-identity and schema compatibility beyond names/types."""
    f = build_fixture(mad, work, "P-base")
    snapshot_paths = [f.rowdb, f.retained_map, f.stable_map]
    snapshot = {str(path): path.read_bytes() for path in snapshot_paths if path.exists()}

    def restore():
        for path, raw in snapshot.items():
            Path(path).write_bytes(raw)

    def table_layout():
        table = table_name(f.rowdb)
        con = sqlite3.connect(f"file:{f.rowdb}?mode=ro", uri=True)
        columns = [(r[1], r[2]) for r in con.execute(f'PRAGMA table_info("{table}")')]
        rows = con.execute(f'SELECT * FROM "{table}"').fetchall()
        con.close()
        return table, columns, rows

    def rebuild(ddl_builder, rename=None):
        rename = rename or {}
        table, columns, rows = table_layout()
        new_columns = [(rename.get(name, name), decl) for name, decl in columns]
        con = sqlite3.connect(str(f.rowdb))
        con.execute('DROP TABLE IF EXISTS "__rebuilt"')
        con.execute(ddl_builder(new_columns).replace("__T", "__rebuilt"))
        names = [name for name, _ in new_columns]
        column_sql = ", ".join(f'"{name}"' for name in names)
        placeholders = ", ".join("?" for _ in names)
        con.executemany(f'INSERT INTO "__rebuilt" ({column_sql}) VALUES ({placeholders})', rows)
        con.execute(f'DROP TABLE "{table}"')
        con.execute(f'ALTER TABLE "__rebuilt" RENAME TO "{table}"')
        con.commit()
        con.close()

    def table_ddl(columns, extras=()):
        parts = [f'"{name}" {decl}' for name, decl in columns] + list(extras)
        return 'CREATE TABLE "__T" (' + ", ".join(parts) + ')'

    def without_rowid():
        table, columns, rows = table_layout()
        index = next(i for i, (_, decl) in enumerate(columns) if "INT" in decl.upper())
        def ddl(new_columns):
            parts = []
            for i, (name, decl) in enumerate(new_columns):
                parts.append(f'"{name}" {decl}' + (' PRIMARY KEY' if i == index else ''))
            return 'CREATE TABLE "__T" (' + ", ".join(parts) + ') WITHOUT ROWID'
        rebuild(ddl)

    def generated(kind, name="generated_extra", expression="'x'", decl="TEXT"):
        def apply():
            rebuild(lambda columns: table_ddl(columns, [
                f'"{name}" {decl} GENERATED ALWAYS AS ({expression}) {kind}']))
        return apply

    def alias_column(target):
        def apply():
            _, by_id = f.map_columns()
            old = next(key for ident, key in by_id.items() if ident.endswith('"note"'))
            def rename_maps(data):
                keys = list(data["columnKeys"])
                if old not in keys:
                    raise KeyError(old)
                metadata = data["columns"].pop(old)
                data["columns"][target] = metadata
                data["columnKeys"] = [target if key == old else key for key in keys]
            f.mutate_both_maps(rename_maps)
            rebuild(lambda columns: table_ddl(columns), rename={old: target})
        return apply

    variants = [
        ("P-without-rowid", without_rowid, "WITHOUT ROWID"),
        ("P-generated-extra-virtual", generated("VIRTUAL"), "generated virtual"),
        ("P-generated-extra-stored", generated("STORED"), "generated stored"),
        ("P-generated-rowid-virtual", generated("VIRTUAL", name="rowid", expression="1", decl="INTEGER"), "generated"),
        ("P-generated-rowid-stored", generated("STORED", name="rowid", expression="1", decl="INTEGER"), "generated"),
        ("P-generated-RoWiD-virtual", generated("VIRTUAL", name="RoWiD", expression="1", decl="INTEGER"), "generated"),
        ("P-explicit-rowid", alias_column("rowid"), "shadows SQLite's rowid identity"),
        ("P-explicit-ROWID", alias_column("ROWID"), "shadows SQLite's rowid identity"),
        ("P-explicit-RoWiD", alias_column("RoWiD"), "shadows SQLite's rowid identity"),
        ("P-explicit-_rowid_", alias_column("_rowid_"), "shadows SQLite's rowid identity"),
        ("P-explicit-oid", alias_column("oid"), "shadows SQLite's rowid identity"),
    ]
    for label, mutate, reason in variants:
        restore()
        mutate()
        assert_refused_everywhere(mad, f, label)
        refusal = f.result()["message"]
        check(f"{label}: refusal names the physical incompatibility ({reason})",
              reason in refusal, refusal)
        restore()
    healthy = f.result()
    summary = f.result(["--summary"])
    inspected = f.inspect()
    check("P healthy physical control recovers after restoring the row database",
          healthy["exit"] == 0 and healthy["rows"] == expected_json_rows()
          and summary["exit"] == 0 and summary["rowCount"] == 12
          and has_verification(summary["verification"], "verified", "not-read")
          and inspected["available"] is True
          and has_verification(inspected["verification"], "verified", "not-read"),
          {"result": healthy["exit"], "summary": summary, "inspect": inspected})

    # Ordinary INTEGER PRIMARY KEY rowid alias remains a supported row table.
    def integer_primary_key():
        table, columns, rows = table_layout()
        index = next(i for i, (_, decl) in enumerate(columns) if "INT" in decl.upper())
        def ddl(new_columns):
            parts = []
            for i, (name, decl) in enumerate(new_columns):
                parts.append(f'"{name}" {decl}' + (' PRIMARY KEY' if i == index else ''))
            return 'CREATE TABLE "__T" (' + ", ".join(parts) + ')'
        rebuild(ddl)
    restore()
    integer_primary_key()
    ipk_result = f.result()
    check("P ordinary INTEGER PRIMARY KEY rowid-alias table stays supported",
          ipk_result["exit"] == 0 and ipk_result["rows"] == expected_json_rows()
          and f.inspect()["available"] is True
          and has_verification(f.inspect()["verification"], "verified", "not-read"), ipk_result)
    restore()

    # Supported historical declared type for Decimal (TEXT without the marker).
    def historical_decimal(fixture):
        _, by_id = fixture.map_columns()
        key = next(k for ident, k in by_id.items() if "amount" in (ident or ""))
        table = table_name(fixture.rowdb)
        con = sqlite3.connect(f"file:{fixture.rowdb}?mode=ro", uri=True)
        info = [(r[1], r[2]) for r in con.execute(f'PRAGMA table_info("{table}")')]
        con.close()
        rebuild_table(fixture.rowdb, [(n, "TEXT" if n == key else d) for n, d in info])
    hist = build_fixture(mad, work, "P-historical-decimal", mutate=historical_decimal)
    hist_result = hist.result()
    hist_summary = hist.result(["--summary"])
    hist_inspect = hist.inspect()
    check("P historical TEXT decimal representation stays readable and verified",
          hist_result["exit"] == 0 and hist_result["rows"] == expected_json_rows()
          and hist_summary["exit"] == 0 and has_verification(hist_summary["verification"], "verified", "not-read")
          and hist_inspect["available"] is True
          and has_verification(hist_inspect["verification"], "verified", "not-read"),
          {"result": hist_result.get("message"), "summary": hist_summary, "inspect": hist_inspect})

    # A legitimate user-facing logical column named rowid maps to a physical
    # c<hash> result column and remains healthy.
    logical = Fixture(mad, work, "P-logical-rowid")
    logical.make_source(rows=None, schema=(
        "CREATE TABLE ledger(entry_id INTEGER PRIMARY KEY, rowid TEXT, "
        "amount TEXT MAD_DECIMAL(12,2) NOT NULL);"))
    con = sqlite3.connect(logical.source)
    con.executemany("INSERT INTO ledger VALUES (?,?,?)",
                    [(1, "r-one", "10.00"), (2, "r-two", "20.50")])
    con.commit(); con.close()
    logical.author(program=(
        "MADQL 1;\nSOURCE ledger;\nQUERY ledger ON ledger AS\n"
        "  SELECT l.entry_id, l.rowid, l.amount FROM ledger AS l ORDER BY l.entry_id ASC;\n"
        "ROOT ledger;\n"))
    logical.refresh()
    logical_proc, logical_payload = logical.json(["result", logical.doc.name])
    logical_cols = [c["key"].rsplit(".", 1)[-1].strip('"') for c in logical_payload.get("columns", [])]
    logical_rows = [dict(zip(logical_cols, row)) for row in logical_payload.get("rows", [])]
    logical_summary = logical.result(["--summary"])
    check("P logical column named rowid keeps its physical c<hash> mapping healthy",
          logical_proc.returncode == 0 and logical_cols == ["amount", "entry_id", "rowid"]
          and logical_rows == [{"amount": "10.00", "entry_id": 1, "rowid": "r-one"},
                               {"amount": "20.50", "entry_id": 2, "rowid": "r-two"}]
          and logical_summary["exit"] == 0
          and has_verification(logical_summary["verification"], "verified", "not-read"),
          {"rows": logical_rows, "summary": logical_summary})

    # A virtual FTS5 table whose column name and empty declared type would
    # otherwise satisfy a Blob result map is refused as non-ordinary.
    virt = Fixture(mad, work, "P-virtual-fts5")
    virt.make_source(rows=None, schema="CREATE TABLE ledger(payload BLOB);")
    con = sqlite3.connect(virt.source)
    con.execute("INSERT INTO ledger VALUES (?)", (b"abc",))
    con.commit(); con.close()
    virt.author(program=(
        "MADQL 1;\nSOURCE ledger;\nQUERY ledger ON ledger AS\n"
        "  SELECT l.payload FROM ledger AS l ORDER BY l.payload ASC;\nROOT ledger;\n"))
    virt.refresh()
    _, virt_by_id = virt.map_columns()
    virt_key = next(k for ident, k in virt_by_id.items() if "payload" in (ident or ""))
    virt_table = table_name(virt.rowdb)
    con = sqlite3.connect(str(virt.rowdb))
    con.execute(f'DROP TABLE "{virt_table}"')
    con.execute(f'CREATE VIRTUAL TABLE "{virt_table}" USING fts5("{virt_key}")')
    con.execute(f'INSERT INTO "{virt_table}" ("{virt_key}") VALUES (\'abc\')')
    con.commit(); con.close()
    assert_refused_everywhere(mad, virt, "P-virtual-fts5")
    check("P virtual FTS5 refusal names non-ordinary virtual table",
          "virtual tables are not supported" in virt.result()["message"], virt.result())

def section_r10a(mad: Mad, work: Path):
    f = build_fixture(mad, work, "I-deleted-row", mutate=lambda x: raw_exec(
        x.rowdb, f'DELETE FROM "{table_name(x.rowdb)}" WHERE rowid = 1'))
    assert_refused_everywhere(mad, f, "deleted row count mismatch")
    f = build_fixture(mad, work, "I-inserted-row")
    _, by_id = f.map_columns()
    key = next(k for ident, k in by_id.items() if "entry_id" in (ident or ""))
    raw_exec(f.rowdb, f'INSERT INTO "{table_name(f.rowdb)}" ("{key}") VALUES (99999)')
    assert_refused_everywhere(mad, f, "inserted row count mismatch")
    def corrupt(f):
        data = bytearray(f.rowdb.read_bytes())
        for i in range(100, min(len(data), 4096)):
            data[i] = 0xFF
        f.rowdb.write_bytes(bytes(data))
    f = build_fixture(mad, work, "I-corrupt-bytes", mutate=corrupt)
    assert_refused_everywhere(mad, f, "corrupted row database")


# ---------------------------------------------------------------- grouped report
G_COLUMNS = ["sale_id", "region", "territory", "item", "qty", "amount"]


def g_rows():
    rows = []
    groups = [("North", "East", 6), ("North", "West", 4), ("South", "West", 5),
              ("South", "", 2), ("South", None, 2), ("East", "Central", 7), ("East", "East", 6)]
    sale = 2001
    for region, territory, count in groups:
        for _ in range(count):
            cents = 1000 + ((sale * 37) % 9000)
            rows.append((sale, region, territory, ["Widget", "Câble", "日本茶", "Gadget", "Café", "Lamp"][sale % 6],
                         1 + (sale % 5), f"{cents // 100}.{cents % 100:02d}"))
            sale += 1
    return rows


def g_reference():
    rows = [dict(zip(G_COLUMNS, r)) for r in g_rows()]
    totals = {}
    for r in rows:
        totals[r["region"]] = totals.get(r["region"], Decimal(0)) + Decimal(r["amount"])
    return {k: format(v, "f") for k, v in totals.items()}, format(sum(totals.values(), Decimal(0)), "f")


def make_grouped(mad, work, name, rows=None, invalid_utf8_row=None, invalid_column=None,
                 hide_detail=False, empty=False):
    f = Fixture(mad, work, name)
    source_rows = [] if empty else (rows if rows is not None else g_rows())
    con = sqlite3.connect(f.source)
    con.execute("""CREATE TABLE sales(
        sale_id INTEGER PRIMARY KEY, region TEXT, territory TEXT, item TEXT,
        qty INTEGER, amount TEXT MAD_DECIMAL(12,2) NOT NULL)""")
    con.executemany("INSERT INTO sales VALUES (?,?,?,?,?,?)", source_rows)
    con.commit(); con.close()
    program = ("MADQL 1;\nSOURCE sales;\nQUERY sales ON sales AS\n"
               "  SELECT s.sale_id, s.region, s.territory, s.item, s.qty, s.amount "
               "FROM sales AS s ORDER BY s.sale_id ASC;\nROOT sales;\n")
    f.author(program=program, source_name="sales")
    proc = f.run(["layout", "init", f.doc.name, "--style", "table", "--out", "init.layout.json", "--json"])
    if proc.returncode != 0:
        raise RuntimeError(f"layout init failed: {proc.stdout} {proc.stderr}")
    init = json.loads((f.case / "init.layout.json").read_text())
    keys = {col: next(item["key"] for item in init["fields"]
                      if item["name"] == col or item["key"].endswith("." + col)) for col in G_COLUMNS}
    sections = {s["type"]: s for s in init["sections"]}
    detail, footer = sections["detail"]["id"], sections["report-footer"]["id"]
    next_id = max(s["id"] for s in init["sections"]) + 1
    header, group_footer = next_id, next_id + 1
    layout = {"version": init.get("version", 1), "document": init["document"], "fields": init["fields"],
              "groups": [{"index": 1, "field": keys["region"], "sections": [header, group_footer],
                          "sort": 0, "weight": 1}],
              "sections": [], "elements": []}
    for section in init["sections"]:
        section = dict(section)
        if section["type"] == "detail":
            section["height"] = 40
            if hide_detail:
                section["visible"] = False
        layout["sections"].append(section)
    layout["sections"] += [
        {"group": 1, "groupField": keys["region"], "height": 30, "id": header,
         "pageBreak": False, "type": "group-header", "visible": True},
        {"group": 1, "groupField": keys["region"], "height": 30, "id": group_footer,
         "pageBreak": True, "type": "group-footer", "visible": True}]
    eid = 1
    def add(kind, section, x, extra):
        nonlocal eid
        base = {"id": eid, "kind": kind, "section": section,
                "frame": {"x": x, "y": 2, "width": 180, "height": 18}, "style": {"size": 10}}
        base.update(extra)
        eid += 1
        layout["elements"].append(base)
    add("group-key", header, 8, {"group": 1, "style": {"bold": True, "size": 12}})
    add("data-field", detail, 8, {"field": keys["sale_id"], "text": "[" + keys["sale_id"] + "]"})
    add("data-field", detail, 90, {"field": keys["item"], "text": "[" + keys["item"] + "]"})
    add("data-field", detail, 200, {"field": keys["qty"], "text": "[" + keys["qty"] + "]"})
    add("data-field", detail, 280, {"field": keys["amount"], "text": "[" + keys["amount"] + "]"})
    add("aggregate", group_footer, 280, {"aggregate": {"function": "sum", "field": keys["amount"],
                                                       "scope": "group", "group": 1}})
    add("aggregate", footer, 280, {"aggregate": {"function": "sum", "field": keys["amount"], "scope": "report"}})
    (f.case / "grouped.layout.json").write_text(json.dumps(layout, indent=2, sort_keys=True))
    proc = f.run(["layout", "apply", "grouped.layout.json", "--against", f.doc.name,
                  "--out", "Report.mad", "--json"])
    if proc.returncode != 0:
        raise RuntimeError(f"layout apply failed: {proc.stdout} {proc.stderr}")
    f.doc = f.case / "Report.mad"
    f.refresh()
    if invalid_utf8_row is not None:
        _, by_id = f.map_columns()
        raw_exec(f.rowdb, f'UPDATE "{table_name(f.rowdb)}" SET "{by_id[invalid_column]}" = '
                          f'CAST(X\'FF\' AS TEXT) WHERE rowid = ?', (invalid_utf8_row,))
    return f


def rendered_aggregates(path: Path):
    data = json.loads(path.read_text(encoding="utf-8"))
    values = []
    detail_rows = 0
    for page in data.get("report", {}).get("pages", []):
        for section in page.get("sections", []):
            if section.get("type") == "Body":
                for row in section.get("rows", []):
                    if any(line.get("kind") == "LabelDynamic" for line in row.get("lines", [])):
                        detail_rows += 1
            if section.get("type") in ("GroupFooter", "ReportFooter"):
                for row in section.get("rows", []):
                    for line in row.get("lines", []):
                        if line.get("kind") == "Aggregate":
                            values.append(line.get("text"))
    return len(data.get("report", {}).get("pages", [])), detail_rows, values


def section_grouped(mad: Mad, work: Path):
    totals, grand = g_reference()
    healthy = make_grouped(mad, work, "G-healthy")
    for fmt in ("json-report", "html", "html-flow", "pdf", "json", "csv", "text"):
        obs = run_export(healthy, fmt)
        check(f"G healthy {fmt} export succeeds", obs["exit"] == 0 and obs["bytes"] > 0, obs["stderr"])
    pages, detail_rows, values = rendered_aggregates(healthy.case / "export-json-report.out")
    expected_values = [totals["East"], totals["North"], totals["South"], grand]
    check("G healthy grouped report has 4 pages, 32 detail rows and exact aggregates",
          pages == 4 and detail_rows == 32 and values == expected_values,
          {"pages": pages, "detailRows": detail_rows, "values": values, "expected": expected_values})
    hidden = make_grouped(mad, work, "G-hidden-detail", hide_detail=True)
    hobs = run_export(hidden, "json-report")
    hpages, hdetail, hvalues = rendered_aggregates(hidden.case / "export-json-report.out")
    check("G hidden detail still renders aggregates without detail rows",
          hobs["exit"] == 0 and hdetail == 0 and hvalues == expected_values, (hobs, hdetail, hvalues))
    zero = make_grouped(mad, work, "G-zero-rows", empty=True)
    zres = zero.result()
    zobs = run_export(zero, "json-report")
    check("G zero-row grouped report result and rendered export succeed",
          zres["exit"] == 0 and zres["rowCount"] == 0 and zobs["exit"] == 0 and zobs["bytes"] > 0,
          {"result": zres, "export": zobs})
    late = make_grouped(mad, work, "G-late-invalid", invalid_utf8_row=32,
                        invalid_column='"sales0"."amount"')
    lres = late.result()
    lsum = late.result(["--summary"])
    check("G late invalid row: full fails E_OUTPUT, summary verified/not-read",
          lres["exit"] == 5 and lres["code"] == "E_OUTPUT"
          and lsum["exit"] == 0 and has_verification(lsum["verification"], "verified", "not-read"),
          {"result": lres, "summary": lsum})
    for fmt in ("json-report", "html", "html-flow", "pdf", "csv", "json", "text"):
        obs = run_export(late, fmt)
        check(f"G late invalid row: {fmt} fails preserving sentinel",
              obs["exit"] == 5 and obs["sentinel_preserved"] and not obs["staging"], obs["stderr"])
    keybad = make_grouped(mad, work, "G-group-key-invalid")
    _, by_id = keybad.map_columns()
    raw_exec(keybad.rowdb, f'UPDATE "{table_name(keybad.rowdb)}" SET "{by_id[chr(34) + "sales0" + chr(34) + "." + chr(34) + "region" + chr(34)]}" = X\'01\' WHERE rowid = 32')
    kres = keybad.result()
    check("G incompatible group-key cell refuses", kres["exit"] == 5 and kres["code"] == "E_OUTPUT", kres)
    for fmt in ("json-report", "html", "html-flow", "pdf", "csv", "text"):
        obs = run_export(keybad, fmt)
        check(f"G group-key incompatible cell: {fmt} fails preserving sentinel",
              obs["exit"] == 5 and obs["sentinel_preserved"], obs["stderr"])


# ---------------------------------------------------------------- composition
C_ORDERS = [
    (1, "Alpha", "North", "120.00", "first"),
    (2, "Beta", "North", "230.50", None),
    (3, "Café", "South", "50.25", "unicode"),
    (4, "Délta", "South", "-10.00", "negative"),
    (5, "Epsilon", "East", "0.00", "zero"),
    (6, "Zürich", "East", "640.10", "single"),
]
C_ADJUSTMENTS = [
    (1, "-5.00", "discount"), (1, "10.00", "bonus"), (2, "1.50", "rounding"),
    (3, "-1.25", "fee"), (4, "2.00", "correction"), (99, "999.00", "orphan"),
]


class ComposedFixture:
    def __init__(self, mad: Mad, work: Path, name: str):
        self.mad = mad
        self.case = (work / name).resolve()
        if self.case.exists():
            shutil.rmtree(self.case)
        self.case.mkdir(parents=True)
        self.home = self.case / "home"
        (self.home / "tmp").mkdir(parents=True)
        (self.home / "Library" / "Caches").mkdir(parents=True)
        self.orders_db = self.case / "orders.sqlite3"
        self.adjustments_db = self.case / "adjustments.sqlite3"
        self.doc = self.case / "Composed.mad"
        self.cache = None
        self.receipt = None
        self._write_sources()
        self._author("orders", "orders", self.orders_db.name, "orders.mad", "orders")
        self._author("adjustments", "adjustments", self.adjustments_db.name, "adjustments.mad", "adjustments")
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
        proc = self.run(["compose", "check", "compose.json", "--json"])
        if proc.returncode != 0:
            raise RuntimeError(f"compose check failed: {proc.stdout} {proc.stderr}")
        proc = self.run(["compose", "build", "compose.json", "--out", "Composed.mad", "--json"])
        if proc.returncode != 0:
            raise RuntimeError(f"compose build failed: {proc.stdout} {proc.stderr}")

    def _write_sources(self):
        con = sqlite3.connect(self.orders_db)
        con.executescript("""CREATE TABLE orders(
            id INTEGER PRIMARY KEY, customer TEXT, region TEXT,
            amount TEXT MAD_DECIMAL(12,2) NOT NULL, note TEXT);""")
        con.executemany("INSERT INTO orders VALUES (?,?,?,?,?)", C_ORDERS)
        con.commit(); con.close()
        con = sqlite3.connect(self.adjustments_db)
        con.executescript("""CREATE TABLE adjustments(
            order_id INTEGER, adjustment TEXT MAD_DECIMAL(12,2) NOT NULL, reason TEXT);""")
        con.executemany("INSERT INTO adjustments VALUES (?,?,?)", C_ADJUSTMENTS)
        con.commit(); con.close()

    def _author(self, name, source_name, source_file, doc_name, table_name_):
        program_map = {
            "orders": ("MADQL 1;\nSOURCE orders;\nQUERY orders ON orders AS\n"
                       "  SELECT o.id, o.customer, o.region, o.amount, o.note FROM orders AS o ORDER BY o.id ASC;\nROOT orders;\n"),
            "adjustments": ("MADQL 1;\nSOURCE adjustments;\nQUERY adjustments ON adjustments AS\n"
                            "  SELECT a.order_id, a.adjustment, a.reason FROM adjustments AS a ORDER BY a.order_id ASC;\nROOT adjustments;\n"),
        }
        bindings = {source_name: {"driver": "sqlite3", "file": source_file}}
        (self.case / f"{name}-bindings.json").write_text(json.dumps(bindings))
        (self.case / f"{name}-program.madql").write_text(program_map[name])
        proc = self.run(["sources", "capture", "--bindings", f"{name}-bindings.json",
                         "--source", source_name, "--out", f"{name}.schema.json", "--json"])
        if proc.returncode != 0:
            raise RuntimeError(f"capture {name} failed: {proc.stdout}")
        proc = self.run(["madql", "save", f"{name}-program.madql", "--bindings", f"{name}-bindings.json",
                         "--snapshot", f"{name}.schema.json", "--out", doc_name, "--json"])
        if proc.returncode != 0:
            raise RuntimeError(f"save {name} failed: {proc.stdout}")

    def run(self, args, timeout=120):
        return self.mad.run(args, self.case, self.home, timeout)

    def json(self, args, timeout=120):
        return self.mad.json(args, self.case, self.home, timeout)

    def refresh(self):
        proc, payload = self.json(["refresh", self.doc.name])
        if proc.returncode != 0 or not payload.get("ok"):
            raise RuntimeError(f"refresh failed: {proc.stdout} {proc.stderr}")
        self.locate_cache()
        return payload

    def locate_cache(self):
        proc, payload = self.json(["inspect", self.doc.name])
        cache_path = (payload.get("cache") or {}).get("path") if isinstance(payload, dict) else None
        candidate = Path(cache_path).parent if isinstance(cache_path, str) and cache_path else None
        if candidate is None or not (candidate / "generation.json").is_file():
            raise RuntimeError(f"no modern composed cache: {payload}")
        self.cache = candidate
        self.receipt = json.loads((candidate / "generation.json").read_text())

    @property
    def stable_map(self):
        return self.cache / f"{self.cache.name}.mdcache"

    @property
    def root_map(self):
        return self.cache / self.receipt["columnMapFile"]

    @property
    def root_rowdb(self):
        return self.cache / self.receipt["rowFile"]

    def node_map(self, node):
        return self.cache / self.receipt["nodes"][node]["columnMapFile"]

    def node_rowdb(self, node):
        return self.cache / self.receipt["nodes"][node]["rowFile"]

    def root_maps(self):
        paths = [self.root_map]
        if self.stable_map.exists() and self.stable_map.resolve() != self.root_map.resolve():
            paths.append(self.stable_map)
        return paths

    def mutate_map(self, path, fn):
        with path.open("rb") as handle:
            data = plistlib.load(handle)
        fn(data)
        with path.open("wb") as handle:
            plistlib.dump(data, handle, fmt=plistlib.FMT_BINARY)

    def mutate_root_maps(self, fn):
        for path in self.root_maps():
            self.mutate_map(path, fn)

    def snapshot_maps(self):
        paths = set(self.root_maps()) | {self.node_map("1"), self.node_map("2")}
        return {str(p): p.read_bytes() for p in paths if p.exists()}

    def restore_maps(self, snap):
        for path, raw in snap.items():
            Path(path).write_bytes(raw)

    def key_for(self, rowdb, identifier):
        for path in self.cache.glob("*.mdcache"):
            data = plistlib.loads(path.read_bytes())
            if data.get("urlFastCache") != rowdb.name:
                continue
            for key in data["columnKeys"]:
                if data["columns"][key].get("identifier") == identifier:
                    return key
        raise KeyError((rowdb, identifier))

    def mutate_node_receipt(self, node, fn):
        data = json.loads((self.cache / "generation.json").read_text())
        fn(data["nodes"][node])
        (self.cache / "generation.json").write_text(json.dumps(data, separators=(",", ":")))
        self.receipt = data

    def destination(self, name):
        path = self.case / name
        path.write_bytes(SENTINEL)
        return path


def composed_reference():
    orders = [dict(zip(["id", "customer", "region", "amount", "note"], r)) for r in C_ORDERS]
    adjs = sorted((dict(zip(["order_id", "adjustment", "reason"], r)) for r in C_ADJUSTMENTS),
                  key=lambda a: a["order_id"])
    root = []
    for o in orders:
        matches = [a for a in adjs if a["order_id"] == o["id"]]
        if matches:
            for a in matches:
                root.append({"order_id": o["id"], "customer": o["customer"], "region": o["region"],
                             "order_amount": o["amount"], "adjustment": a["adjustment"], "reason": a["reason"]})
        else:
            root.append({"order_id": o["id"], "customer": o["customer"], "region": o["region"],
                         "order_amount": o["amount"], "adjustment": None, "reason": None})
    return root, orders, adjs


def compact_result(resp):
    res = resp.get("result") if isinstance(resp, dict) else None
    if not isinstance(res, dict):
        return {"ok": resp.get("ok") if isinstance(resp, dict) else None,
                "error": resp.get("error") if isinstance(resp, dict) else resp}
    rows = res.get("rows")
    return {
        "ok": resp.get("ok"), "error": resp.get("error"), "rowCount": res.get("rowCount"),
        "rows": rows if isinstance(rows, list) else None,
        "generation": res.get("generation"), "publishedAt": res.get("publishedAt"),
        "verification": res.get("verification"), "data": res.get("data"),
    }


def section_query_scoped(mad: Mad, work: Path):
    """Query-scoped schema resolution for independent composition nodes."""
    case = (work / "Q-scoped").resolve()
    if case.exists():
        shutil.rmtree(case)
    case.mkdir(parents=True)
    home = case / "home"
    (home / "tmp").mkdir(parents=True)
    (home / "Library" / "Caches").mkdir(parents=True)

    def run_json(args):
        return mad.json(args, case, home)

    def make_leaf(name, source, amount_decl, rows):
        db = case / f"{name}.sqlite3"
        con = sqlite3.connect(db)
        con.executescript(
            f"CREATE TABLE amounts(id INTEGER PRIMARY KEY, amount {amount_decl} NOT NULL);")
        con.executemany("INSERT INTO amounts VALUES (?,?)", rows)
        con.commit(); con.close()
        (case / f"{name}-bindings.json").write_text(
            json.dumps({source: {"driver": "sqlite3", "file": db.name}}))
        (case / f"{name}.madql").write_text(
            f"MADQL 1;\nSOURCE {source};\nQUERY q ON {source} AS\n"
            f"  SELECT a.id, a.amount FROM amounts AS a ORDER BY a.id ASC;\nROOT q;\n")
        proc, _ = run_json(["sources", "capture", "--bindings", f"{name}-bindings.json",
                            "--source", source, "--out", f"{name}.schema.json"])
        if proc.returncode != 0:
            raise RuntimeError(f"capture failed: {proc.stdout} {proc.stderr}")
        proc, _ = run_json(["madql", "save", f"{name}.madql", "--bindings", f"{name}-bindings.json",
                            "--snapshot", f"{name}.schema.json", "--out", f"{name}.mad"])
        if proc.returncode != 0:
            raise RuntimeError(f"madql save failed: {proc.stdout} {proc.stderr}")

    make_leaf("invoices", "invoices", "TEXT MAD_DECIMAL(12,2)",
              [(1, "120.00"), (2, "230.50"), (3, "50.25")])
    make_leaf("rates", "rates", "TEXT MAD_DECIMAL(18,6)",
              [(1, "1.123456"), (2, "2.000000"), (3, "3.500000")])
    make_leaf("inventory", "inventory", "INTEGER", [(1, 5), (2, -2), (3, 10)])
    manifest = {
        "version": 1,
        "inputs": {"invoices": "invoices.mad", "rates": "rates.mad", "inventory": "inventory.mad"},
        "nodes": [
            {"name": "invoice_rates", "left": "invoices", "right": "rates", "kind": "left",
             "on": [{"leftKey": "id", "rightKey": "id"}],
             "outputs": [
                 {"input": "invoices", "key": "id", "as": "id"},
                 {"input": "invoices", "key": "amount", "as": "invoice_amount"},
                 {"input": "rates", "key": "amount", "as": "rate_amount"}]},
            {"name": "joined", "left": "invoice_rates", "right": "inventory", "kind": "left",
             "on": [{"leftKey": "id", "rightKey": "id"}],
             "outputs": [
                 {"input": "invoice_rates", "key": "id", "as": "id"},
                 {"input": "invoice_rates", "key": "invoice_amount", "as": "invoice_amount"},
                 {"input": "invoice_rates", "key": "rate_amount", "as": "rate_amount"},
                 {"input": "inventory", "key": "amount", "as": "stock_amount"}]}],
        "root": "joined"}
    (case / "compose.json").write_text(json.dumps(manifest, indent=2))
    for cmd in (["compose", "check", "compose.json"],
                ["compose", "build", "compose.json", "--out", "Composed.mad"]):
        proc, payload = run_json(cmd)
        if proc.returncode != 0:
            raise RuntimeError(f"{cmd}: {proc.stdout} {proc.stderr}")
    proc, payload = run_json(["refresh", "Composed.mad"])
    if proc.returncode != 0 or not payload.get("ok"):
        raise RuntimeError(f"refresh failed: {proc.stdout} {proc.stderr}")
    proc, inspected = run_json(["inspect", "Composed.mad"])
    if proc.returncode != 0:
        raise RuntimeError(f"inspect failed: {proc.stdout} {proc.stderr}")
    ids = {q["name"]: q["id"] for q in inspected["document"]["queries"]}
    cache = Path(inspected["cache"]["path"]).parent
    role_map = {
        "invoices": cache / json.loads((cache / "generation.json").read_text())["nodes"][str(ids["invoices"])]["columnMapFile"],
        "rates": cache / json.loads((cache / "generation.json").read_text())["nodes"][str(ids["rates"])]["columnMapFile"],
        "inventory": cache / json.loads((cache / "generation.json").read_text())["nodes"][str(ids["inventory"])]["columnMapFile"],
        "invoice_rates": cache / json.loads((cache / "generation.json").read_text())["nodes"][str(ids["invoice_rates"])]["columnMapFile"],
    }
    root_map = cache / json.loads((cache / "generation.json").read_text())["columnMapFile"]
    rowdb_by_role = {
        role: cache / json.loads((cache / "generation.json").read_text())["nodes"][str(ids[role])]["rowFile"]
        for role in ("invoices", "rates", "inventory", "invoice_rates")
    }
    snapshot_paths = list(cache.glob("*.mdcache")) + [cache / "generation.json"]
    snapshot = {str(path): path.read_bytes() for path in snapshot_paths if path.exists()}
    receipt_snapshot = json.loads((cache / "generation.json").read_text())

    def restore():
        for path, raw in snapshot.items():
            Path(path).write_bytes(raw)

    def summary_for(query_id=None, role="root"):
        args = ["result", "Composed.mad"]
        if query_id is not None:
            args += ["--query", str(query_id)]
        args.append("--summary")
        proc, payload = run_json(args)
        view = summary_view(proc, payload)
        return role, view

    def probe_all():
        result = {}
        for role in ("root", "invoices", "rates", "inventory", "invoice_rates"):
            qid = None if role == "root" else ids[role]
            _, view = summary_for(qid, role)
            result[role] = view
        proc, payload = run_json(["inspect", "Composed.mad"])
        result["inspect"] = inspect_view(proc, payload)
        return result

    def mutate_map_precision(path, fragment, precision):
        data = plistlib.loads(path.read_bytes())
        changed = False
        for key in data["columnKeys"]:
            col = data["columns"][key]
            if fragment in (col.get("identifier") or ""):
                col["dataPercision"] = precision
                changed = True
        if not changed:
            raise RuntimeError(f"map {path.name} has no {fragment}")
        path.write_bytes(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))

    healthy = probe_all()
    check("Q healthy three-leaf same-alias composition verifies every query",
          all(healthy[role]["exit"] == 0 and healthy[role]["ok"] is True
              and healthy[role]["rowCount"] == 3
              and has_verification(healthy[role]["verification"], "verified", "not-read")
              for role in ("root", "invoices", "rates", "inventory", "invoice_rates"))
          and healthy["inspect"]["available"] is True
          and has_verification(healthy["inspect"]["verification"], "verified", "not-read"),
          healthy)
    def leaf_amount_meta(role):
        data = plistlib.loads(role_map[role].read_bytes())
        for key in data["columnKeys"]:
            col = data["columns"][key]
            if (col.get("identifier") or "").endswith('"amount"'):
                return col.get("identifier"), col.get("type"), col.get("dataPercision")
        return None
    leaf_meta = {role: leaf_amount_meta(role) for role in ("invoices", "rates", "inventory")}
    check("Q nodes share identical physical identifiers but distinct declarations",
          leaf_meta["invoices"] == ('"amounts0"."amount"', 16, 2)
          and leaf_meta["rates"] == ('"amounts0"."amount"', 16, 6)
          and leaf_meta["inventory"] == ('"amounts0"."amount"', 8, 0), leaf_meta)

    # One node's scale altered must refuse that node only; unrelated node/root stay verified.
    mutate_map_precision(role_map["rates"], '"amount"', 0)
    state = probe_all()
    check("Q altered rates scale refuses only the rates node (query-scoped declaration)",
          state["rates"]["exit"] == 4 and state["rates"]["code"] == "E_GENERATION"
          and "records scale 0" in state["rates"]["message"]
          and "declares scale 6" in state["rates"]["message"]
          and all(state[role]["exit"] == 0 and has_verification(state[role]["verification"], "verified", "not-read")
                  for role in ("root", "invoices", "inventory", "invoice_rates"))
          and state["inspect"]["available"] is True
          and has_verification(state["inspect"]["verification"], "verified", "not-read"),
          state)
    restore()

    # Swap scale metadata between two nodes with identical identifiers.
    mutate_map_precision(role_map["rates"], '"amount"', 2)
    mutate_map_precision(role_map["invoices"], '"amount"', 6)
    state = probe_all()
    check("Q swapped scales between identical-identifier nodes refuse both nodes",
          state["rates"]["exit"] == 4 and state["invoices"]["exit"] == 4
          and state["rates"]["code"] == "E_GENERATION" and state["invoices"]["code"] == "E_GENERATION"
          and all(state[role]["exit"] == 0 and has_verification(state[role]["verification"], "verified", "not-read")
                  for role in ("root", "inventory", "invoice_rates")),
          state)
    restore()

    # Wrong logical kind agreed across map, receipt and physical table in one node.
    inv_id = ids["invoices"]
    inv_map = role_map["invoices"]
    map_data = plistlib.loads(inv_map.read_bytes())
    amount_key = next(key for key in map_data["columnKeys"]
                      if (map_data["columns"][key].get("identifier") or "").endswith('"amount"'))
    for key in map_data["columnKeys"]:
        col = map_data["columns"][key]
        if (col.get("identifier") or "").endswith('"amount"'):
            col["type"] = 9
            col["dataPercision"] = 0
    inv_map.write_bytes(plistlib.dumps(map_data, fmt=plistlib.FMT_BINARY))
    receipt = json.loads((cache / "generation.json").read_text())
    for col in receipt["nodes"][str(inv_id)]["columns"]:
        if (col.get("key") or "").endswith('"amount"'):
            col["type"] = "MADDataTypeNumber"
            col["encoding"] = "decimal-string"
    (cache / "generation.json").write_text(json.dumps(receipt, separators=(",", ":")))
    inv_rowdb = rowdb_by_role["invoices"]
    table = table_name(inv_rowdb)
    con = sqlite3.connect(f"file:{inv_rowdb}?mode=ro", uri=True)
    info = [(r[1], r[2]) for r in con.execute(f'PRAGMA table_info("{table}")')]
    con.close()
    rebuild_table(inv_rowdb, [(n, "NUMERIC" if n == amount_key else d) for n, d in info])
    state = probe_all()
    check("Q wrong-kind node agreeing across map/receipt/table is refused by its own declaration",
          state["invoices"]["exit"] == 4 and state["invoices"]["code"] == "E_GENERATION"
          and "MADDataTypeNumber" in state["invoices"]["message"]
          and "MADDataTypeDecimal" in state["invoices"]["message"]
          and all(state[role]["exit"] == 0 and has_verification(state[role]["verification"], "verified", "not-read")
                  for role in ("root", "rates", "inventory", "invoice_rates"))
          and state["inspect"]["available"] is True
          and has_verification(state["inspect"]["verification"], "verified", "not-read"),
          state)
    restore()

    # Composed root output uses its own query declaration and scale.
    root_data = plistlib.loads(root_map.read_bytes())
    for key in root_data["columnKeys"]:
        col = root_data["columns"][key]
        if col.get("identifier") == "invoice_amount":
            col["dataPercision"] = 0
    root_map.write_bytes(plistlib.dumps(root_data, fmt=plistlib.FMT_BINARY))
    proc, payload = run_json(["result", "Composed.mad"])
    root_full = summary_view(proc, payload)
    proc, payload = run_json(["inspect", "Composed.mad"])
    root_inspect = inspect_view(proc, payload)
    check("Q composed root output scale is checked against the root query declaration",
          root_full["exit"] == 4 and root_full["code"] == "E_GENERATION"
          and "invoice_amount" in root_full["message"]
          and "records scale 0" in root_full["message"]
          and "declares scale 2" in root_full["message"]
          and root_inspect["available"] is False
          and has_verification(root_inspect["verification"], "invalid", "not-read"),
          {"root": root_full, "inspect": root_inspect})
    restore()
    recovered = probe_all()
    check("Q healthy composition recovers after restoring node and root maps",
          all(recovered[role]["exit"] == 0 and recovered[role]["rowCount"] == 3
              and has_verification(recovered[role]["verification"], "verified", "not-read")
              for role in ("root", "invoices", "rates", "inventory", "invoice_rates")),
          recovered)

def section_composition(mad: Mad, work: Path):
    root_ref, orders_ref, adjs_ref = composed_reference()
    f = ComposedFixture(mad, work, "H-healthy")
    f.refresh()
    proc, root_payload = f.json(["result", f.doc.name])
    keys = ["order_id", "customer", "region", "order_amount", "adjustment", "reason"]
    root_rows = [dict(zip(keys, row)) for row in root_payload.get("rows", [])] if root_payload.get("ok") else None
    want_root = sorted(root_ref, key=lambda r: (r["order_id"], r["adjustment"] or "", r["reason"] or ""))
    got_root = sorted(root_rows, key=lambda r: (r["order_id"], r["adjustment"] or "", r["reason"] or "")) if root_rows else None
    check("H healthy composed root rows match independent reference",
          proc.returncode == 0 and got_root == want_root, root_payload.get("rows"))
    proc, node_payload = f.json(["result", f.doc.name, "--query", "1"])
    node_cols = [c["key"] for c in node_payload.get("columns", [])] if node_payload.get("ok") else []
    node_rows = [dict(zip(node_cols, row)) for row in node_payload.get("rows", [])] if node_payload.get("ok") else None
    node_norm = [{k.rsplit(".", 1)[-1].strip('"'): v for k, v in r.items()} for r in node_rows] if node_rows else None
    want_orders = sorted([dict(zip(["id", "customer", "region", "amount", "note"], o)) for o in C_ORDERS],
                         key=lambda r: r["id"])
    check("H healthy composed leaf rows match independent reference",
          proc.returncode == 0 and node_norm is not None
          and sorted(node_norm, key=lambda r: r["id"]) == want_orders, node_payload.get("rows"))
    check("H receipt definition fingerprint binds the document bytes",
          f.receipt.get("definitionSha256") == hashlib.sha256(f.doc.read_bytes()).hexdigest()
          and f.receipt.get("rowCount") == 7 and f.receipt["nodes"]["1"]["rowCount"] == 6
          and f.receipt["generation"] != f.receipt["nodes"]["1"]["generation"], f.receipt)
    insp = inspect_view(*f.json(["inspect", f.doc.name]))
    check("H composed inspect reports verified metadata-only root",
          insp["available"] is True and insp["rowCount"] == 7
          and has_verification(insp["verification"], "verified", "not-read"), insp)
    with ServeSession(f) as serve:
        opened = serve.open(f.doc)
        handle = (opened.get("result") or {}).get("handle")
        root_resp = compact_result(serve.node_result(handle))
        node_resp = compact_result(serve.node_result(handle, query=1))
        meta_resp = compact_result(serve.node_result(handle, query=2, summary=True))
        check("H compose serve root and leaf are verified/read",
              root_resp["ok"] is True and len(root_resp["rows"] or []) == 7
              and has_verification(root_resp["verification"], "verified", "read")
              and node_resp["ok"] is True and len(node_resp["rows"] or []) == 6
              and has_verification(node_resp["verification"], "verified", "read"), (root_resp, node_resp))
        check("H compose serve summary is verified/not-read",
              meta_resp["ok"] is True and meta_resp["rowCount"] == 6
              and has_verification(meta_resp["verification"], "verified", "not-read"), meta_resp)
        root_gen = root_resp["generation"]
        node_gen = node_resp["generation"]
        wrong_node = f.destination("H-wrong-node.out")
        wrong_leaf = serve.export(handle, query=1, generation=root_gen, path=wrong_node)
        wrong_root = f.destination("H-wrong-root.out")
        wrong_root_resp = serve.export(handle, generation=node_gen, path=wrong_root)
        check("H wrong-node reviewed export is refused and preserves destinations",
              wrong_leaf.get("ok") is False and wrong_node.read_bytes() == SENTINEL
              and wrong_root_resp.get("ok") is False and wrong_root.read_bytes() == SENTINEL,
              (wrong_leaf, wrong_root_resp))
        root_file = f.destination("H-reviewed-root.out")
        good_root = serve.export(handle, generation=root_gen, path=root_file)
        node_file = f.destination("H-reviewed-node.out")
        good_node = serve.export(handle, query=1, generation=node_gen, path=node_file)
        check("H reviewed root and leaf exports succeed with reviewed bytes",
              good_root.get("ok") is True and good_node.get("ok") is True
              and root_file.read_bytes() != SENTINEL and node_file.read_bytes() != SENTINEL
              and b"120.00" in root_file.read_bytes(), (good_root, good_node))

    # H node scale corruption: leaf refused, root still healthy, restore recovers.
    snap = f.snapshot_maps()
    f.mutate_map(f.node_map("1"), lambda d: [d["columns"][k].__setitem__("dataPercision", 0)
                                              for k in d["columnKeys"] if "amount" in d["columns"][k]["identifier"]])
    root_sum = f.json(["result", f.doc.name, "--summary"])[1]
    node_sum = f.json(["result", f.doc.name, "--query", "1", "--summary"])[1]
    root_proc, root_pl = f.json(["result", f.doc.name])
    node_proc, node_pl = f.json(["result", f.doc.name, "--query", "1"])
    node_dest = f.destination("H-node-scale.out")
    node_exp = f.run(["export", f.doc.name, "--cached", "--query", "1", "--format", "csv", "--out", str(node_dest)])
    check("H node scale corruption leaves root healthy and refuses node",
          root_sum.get("ok") is True and root_proc.returncode == 0
          and node_sum.get("ok") is False and node_sum.get("rowCount") is None
          and node_proc.returncode == 4 and node_dest.read_bytes() == SENTINEL,
          {"root": root_sum, "node": node_sum, "nodeProc": node_proc})
    with ServeSession(f) as serve:
        opened = serve.open(f.doc)
        handle = (opened.get("result") or {}).get("handle")
        root_ok = serve.node_result(handle, summary=True)
        node_bad = serve.node_result(handle, query=1, summary=True)
        check("H serve root remains readable while requested node is refused (no substitution)",
              root_ok.get("ok") is True and node_bad.get("ok") is False
              and (root_ok.get("result") or {}).get("query") == 3, {"root": root_ok, "node": node_bad})
    f.restore_maps(snap)
    node_recovered = f.json(["result", f.doc.name, "--query", "1", "--summary"])[1]
    check("H node becomes healthy again after restoring the map",
          node_recovered.get("ok") is True and node_recovered.get("rowCount") == 6, node_recovered)

    # H node all-layer wrong type (map, receipt and table declared INTEGER).
    node_map = f.node_map("1")
    f.mutate_map(node_map, lambda d: [d["columns"][k].__setitem__("type", 8)
                                      for k in d["columnKeys"] if "amount" in d["columns"][k]["identifier"]])
    def node_receipt(entry):
        for col in entry["columns"]:
            if "amount" in col["key"]:
                col["type"] = "MADDataTypeInteger"; col["encoding"] = "number"
    f.mutate_node_receipt("1", node_receipt)
    rowdb = f.node_rowdb("1")
    key = f.key_for(rowdb, '"orders0"."amount"')
    table = table_name(rowdb)
    con = sqlite3.connect(f"file:{rowdb}?mode=ro", uri=True)
    info = [(r[1], r[2]) for r in con.execute(f'PRAGMA table_info("{table}")')]
    con.close()
    rebuild_table(rowdb, [(n, "INTEGER" if n == key else d) for n, d in info])
    node_bad = f.json(["result", f.doc.name, "--query", "1"])[1]
    root_ok = f.json(["result", f.doc.name])[1]
    check("H node metadata agreeing on wrong logical type is refused without substituting root",
          node_bad.get("ok") is False and "MADDataTypeInteger" in json.dumps(node_bad)
          and root_ok.get("ok") is True and root_ok.get("rowCount") == 7,
          {"node": node_bad, "root": root_ok.get("rowCount")})

    # H healthy offline reads, offline refusal, cache stability and refresh recovery.
    f2 = ComposedFixture(mad, work, "H-offline-retry")
    f2.refresh()
    snap2 = f2.snapshot_maps()
    receipt_hash = hashlib.sha256((f2.cache / "generation.json").read_bytes()).hexdigest()
    f2.orders_db.rename(f2.case / "orders.offline")
    f2.adjustments_db.rename(f2.case / "adjustments.offline")
    off_root = f2.json(["result", f2.doc.name, "--summary"])[1]
    off_node = f2.json(["result", f2.doc.name, "--query", "1", "--summary"])[1]
    check("H cached composed reads work offline",
          off_root.get("ok") is True and off_node.get("ok") is True
          and has_verification(off_root.get("verification"), "verified", "not-read"), (off_root, off_node))
    f2.mutate_map(f2.node_map("1"), lambda d: [d["columns"][k].__setitem__("dataPercision", 0)
                                                for k in d["columnKeys"] if "amount" in d["columns"][k]["identifier"]])
    cache_before = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                    for p in f2.cache.iterdir() if p.is_file() and p.name != ".publication.lock"}
    failed = f2.json(["result", f2.doc.name, "--query", "1"])[1]
    cache_after = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                   for p in f2.cache.iterdir() if p.is_file() and p.name != ".publication.lock"}
    check("H offline validation failure refuses E_GENERATION without reconnect or cache edits",
          failed.get("ok") is False and (failed.get("error") or {}).get("code") == "E_GENERATION"
          and not f2.orders_db.exists() and not f2.adjustments_db.exists()
          and cache_before == cache_after
          and hashlib.sha256((f2.cache / "generation.json").read_bytes()).hexdigest() == receipt_hash
          and (f2.cache / ".publication.lock").exists(),
          {"error": failed.get("error"), "offline": not f2.orders_db.exists(), "stable": cache_before == cache_after})
    f2.restore_maps(snap2)
    recovered = f2.json(["result", f2.doc.name, "--query", "1"])[1]
    check("H offline node recovers after map restore without refreshing",
          recovered.get("ok") is True and recovered.get("rowCount") == 6, recovered)
    (f2.case / "orders.offline").rename(f2.orders_db)
    (f2.case / "adjustments.offline").rename(f2.adjustments_db)
    old_generations = (f2.receipt["generation"], f2.receipt["nodes"]["1"]["generation"])
    f2.mutate_map(f2.node_map("1"), lambda d: [d["columns"][k].__setitem__("dataPercision", 0)
                                                for k in d["columnKeys"] if "amount" in d["columns"][k]["identifier"]])
    refresh_proc, refresh_payload = f2.json(["refresh", f2.doc.name])
    f2.locate_cache()
    new_generations = (f2.receipt["generation"], f2.receipt["nodes"]["1"]["generation"])
    refreshed = f2.json(["result", f2.doc.name, "--query", "1"])[1]
    check("H refresh rebuilds a healthy composed publication after failure",
          refresh_proc.returncode == 0 and refresh_payload.get("ok") is True
          and old_generations != new_generations and refreshed.get("ok") is True
          and refreshed.get("rowCount") == 6, {"refresh": refresh_payload, "node": refreshed})

    # H reviewed generation schema validation (current receipt) and pins.
    f3 = ComposedFixture(mad, work, "H-reviewed-invalid")
    f3.refresh()
    snap3 = f3.snapshot_maps()
    root_gen = f3.receipt["generation"]
    node_gen = f3.receipt["nodes"]["1"]["generation"]
    f3.mutate_map(f3.node_map("1"), lambda d: [d["columns"][k].__setitem__("dataPercision", 0)
                                                for k in d["columnKeys"] if "amount" in d["columns"][k]["identifier"]])
    bad_dest = f3.destination("H-reviewed-bad-node.out")
    good_dest = f3.destination("H-reviewed-good-root.out")
    with ServeSession(f3) as serve:
        opened = serve.open(f3.doc)
        handle = (opened.get("result") or {}).get("handle")
        bad = serve.export(handle, query=1, generation=node_gen, path=bad_dest)
        good = serve.export(handle, generation=root_gen, path=good_dest)
    check("H reviewed node generation with invalid metadata is refused; root remains exportable",
          bad.get("ok") is False and bad_dest.read_bytes() == SENTINEL
          and good.get("ok") is True and good_dest.read_bytes() != SENTINEL, (bad, good))
    f3.restore_maps(snap3)
    healthy_dest = f3.destination("H-reviewed-healthy-node.out")
    with ServeSession(f3) as serve:
        opened = serve.open(f3.doc)
        handle = (opened.get("result") or {}).get("handle")
        healthy = serve.export(handle, query=1, generation=node_gen, path=healthy_dest)
    check("H reviewed node generation exports after restore",
          healthy.get("ok") is True and healthy_dest.read_bytes() != SENTINEL, healthy)

    # Pins keep a reviewed generation's bytes while a competing session publishes.
    with ServeSession(f3) as reader_a:
        opened = reader_a.open(f3.doc)
        ha = (opened.get("result") or {}).get("handle")
        node_a = reader_a.node_result(ha)
        leaf_a = reader_a.node_result(ha, query=1)
        exp_root_a = reader_a.export(ha, generation=root_gen)
        exp_node_a = reader_a.export(ha, query=1, generation=node_gen)
        data_root_a = (exp_root_a.get("result") or {}).get("data") or ""
        data_node_a = (exp_node_a.get("result") or {}).get("data") or ""
        con = sqlite3.connect(f3.orders_db)
        con.execute("UPDATE orders SET amount = '777.77' WHERE id = 1")
        con.commit(); con.close()
        with ServeSession(f3) as reader_b:
            open_b = reader_b.open(f3.doc)
            hb = (open_b.get("result") or {}).get("handle")
            refresh_b = reader_b.request("refresh", {"handle": hb})
            gen_b = (refresh_b.get("result") or {}).get("generation")
            exp_b = reader_b.export(hb, generation=gen_b)
        reviewed_root_a = reader_a.export(ha, generation=root_gen)
        reviewed_node_a = reader_a.export(ha, query=1, generation=node_gen)
        out_root_a = (reviewed_root_a.get("result") or {}).get("data") or ""
        out_node_a = (reviewed_node_a.get("result") or {}).get("data") or ""
        out_b = (exp_b.get("result") or {}).get("data") or ""
        check("H reviewed pins keep old generation bytes while another session publishes",
              node_a.get("ok") is True and leaf_a.get("ok") is True
              and "120.00" in data_root_a and "120" in data_node_a and "777" not in data_node_a
              and reviewed_root_a.get("ok") is True and reviewed_node_a.get("ok") is True
              and "120.00" in out_root_a and "777.77" not in out_root_a
              and "120" in out_node_a and "777" not in out_node_a
              and exp_b.get("ok") is True and "777.77" in out_b,
              {"reviewRoot": out_root_a[:80], "reviewNode": out_node_a[:80], "new": out_b[:80]})


def section_serve_verification_states(mad: Mad, work: Path):
    """Serve verification labels and reviewed-generation retention across races."""
    # Ordinary publication: open, healthy in-session refresh, rows-capped preview.
    f = build_fixture(mad, work, "S-ordinary-states")
    old_generation = f.receipt["generation"]
    old_published = f.receipt["publishedAt"]
    with ServeSession(f) as serve:
        opened = serve.open(f.doc)
        handle = (opened.get("result") or {}).get("handle")
        initial = compact_result(serve.node_result(handle, summary=True))
        initial_full = compact_result(serve.node_result(handle))
        check("S newly opened published result is verified with publication time",
              opened.get("ok") is True and initial["ok"] is True
              and initial["rowCount"] == 12
              and initial["generation"] == old_generation
              and initial["publishedAt"] == old_published
              and has_verification(initial["verification"], "verified", "not-read")
              and initial_full["ok"] is True and len(initial_full["rows"] or []) == 12
              and has_verification(initial_full["verification"], "verified", "read"),
              {"initial": initial, "full": initial_full})
        refreshed = serve.request("refresh", {"handle": handle})
        new_generation = (refreshed.get("result") or {}).get("generation")
        new_receipt = json.loads((f.cache / "generation.json").read_text())
        after_refresh = compact_result(serve.node_result(handle, summary=True))
        after_refresh_full = compact_result(serve.node_result(handle))
        check("S healthy in-session clean refresh is verified as its new generation",
              refreshed.get("ok") is True and (refreshed.get("result") or {}).get("published") is True
              and new_generation != old_generation and new_generation == new_receipt["generation"]
              and after_refresh["ok"] is True and after_refresh["rowCount"] == 12
              and after_refresh["generation"] == new_generation
              and after_refresh["publishedAt"] == new_receipt["publishedAt"]
              and has_verification(after_refresh["verification"], "verified", "not-read")
              and after_refresh_full["ok"] is True
              and has_verification(after_refresh_full["verification"], "verified", "read"),
              {"refresh": refreshed, "summary": after_refresh})
        preview = serve.request("refresh", {"handle": handle, "rows": 1})
        preview_generation = (preview.get("result") or {}).get("generation")
        preview_summary = compact_result(serve.node_result(handle, summary=True))
        preview_full = compact_result(serve.node_result(handle))
        check("S rows-capped preview is a session result, never invalid despite an on-disk receipt",
              preview.get("ok") is True and (preview.get("result") or {}).get("published") is False
              and preview_summary["ok"] is True and preview_summary["rowCount"] == 1
              and preview_summary["generation"] == preview_generation
              and preview_summary["publishedAt"] is None
              and has_verification(preview_summary["verification"], "session", "not-read")
              and preview_full["ok"] is True and len(preview_full["rows"] or []) == 1
              and has_verification(preview_full["verification"], "session", "read"),
              {"preview": preview, "summary": preview_summary, "full": preview_full})

    # Dirty-definition session preview over an existing publication, then promotion.
    pf = ComposedFixture(mad, work, "S-preview-existing")
    pf.refresh()
    published_root = pf.receipt["generation"]
    with ServeSession(pf) as serve:
        opened = serve.open(pf.doc)
        handle = (opened.get("result") or {}).get("handle")
        layout = serve.request("layout-model", {"handle": handle}).get("result") or {}
        detail = next(section for section in layout.get("sections", [])
                      if section.get("title") == "Report Detail")
        edit = serve.request("set-section", {"handle": handle, "section": detail["id"],
                                             "height": detail["height"] + 10})
        preview = serve.request("refresh", {"handle": handle})
        preview_generation = (preview.get("result") or {}).get("generation")
        preview_summary = compact_result(serve.node_result(handle, summary=True))
        preview_full = compact_result(serve.node_result(handle))
        on_disk = json.loads((pf.cache / "generation.json").read_text())
        check("S dirty preview over an existing publication is session-labelled; publication untouched",
              edit.get("ok") is True and preview.get("ok") is True
              and (preview.get("result") or {}).get("published") is False
              and preview_summary["ok"] is True
              and preview_summary["generation"] == preview_generation
              and preview_summary["publishedAt"] is None
              and has_verification(preview_summary["verification"], "session", "not-read")
              and preview_full["ok"] is True
              and has_verification(preview_full["verification"], "session", "read")
              and on_disk["generation"] == published_root,
              {"preview": preview, "summary": preview_summary, "onDisk": on_disk["generation"]})
        saved = serve.request("write", {"handle": handle, "out": str(pf.doc)})
        promoted_generation = (saved.get("result") or {}).get("generation")
        after_promo = compact_result(serve.node_result(handle, summary=True))
        after_promo_full = compact_result(serve.node_result(handle))
        promoted_receipt = json.loads((pf.cache / "generation.json").read_text())
        check("S promoted preview becomes a verified publication without misclassifying it",
              saved.get("ok") is True and (saved.get("result") or {}).get("promoted") is True
              and promoted_receipt["generation"] == preview_generation
              and after_promo["ok"] is True and after_promo["rowCount"] == 7
              and after_promo["generation"] == preview_generation
              and after_promo["publishedAt"] == promoted_receipt["publishedAt"]
              and has_verification(after_promo["verification"], "verified", "not-read")
              and after_promo_full["ok"] is True
              and has_verification(after_promo_full["verification"], "verified", "read"),
              {"saved": saved, "summary": after_promo})

    # Composed reviewed generations survive a competing refresh without becoming invalid.
    cf = ComposedFixture(mad, work, "S-composed-competing")
    cf.refresh()
    inspect_proc, inspect_payload = cf.json(["inspect", cf.doc.name])
    query_ids = {q["name"]: q["id"] for q in inspect_payload["document"]["queries"]}
    orders_id = query_ids["orders"]
    root_old = cf.receipt["generation"]
    node_old = cf.receipt["nodes"][str(orders_id)]["generation"]
    published_old = cf.receipt["publishedAt"]
    node_rows = cf.receipt["nodes"][str(orders_id)]["rowCount"]
    reader_a = ServeSession(cf).__enter__()
    reader_a2 = ServeSession(cf).__enter__()
    reader_b = ServeSession(cf).__enter__()
    try:
        opened_a = reader_a.open(cf.doc)
        handle_a = (opened_a.get("result") or {}).get("handle")
        root_a_before = compact_result(reader_a.node_result(handle_a, summary=True))
        leaf_a_before = compact_result(reader_a.node_result(handle_a, query=orders_id, summary=True))
        # A2 reads only the root before the competing publication; its node is not installed.
        opened_a2 = reader_a2.open(cf.doc)
        handle_a2 = (opened_a2.get("result") or {}).get("handle")
        root_a2_before = compact_result(reader_a2.node_result(handle_a2, summary=True))
        opened_b = reader_b.open(cf.doc)
        handle_b = (opened_b.get("result") or {}).get("handle")
        root_export_before = reader_a.export(handle_a, generation=root_old)
        leaf_export_before = reader_a.export(handle_a, query=orders_id, generation=node_old)
        con = sqlite3.connect(cf.orders_db)
        con.execute("UPDATE orders SET amount = '777.77' WHERE id = 1")
        con.commit(); con.close()
        refreshed_b = reader_b.request("refresh", {"handle": handle_b})
        root_new = (refreshed_b.get("result") or {}).get("generation")
        new_receipt = json.loads((cf.cache / "generation.json").read_text())
        node_new = new_receipt["nodes"][str(orders_id)]["generation"]
        published_new = new_receipt["publishedAt"]
        check("S competing session publishes a distinct root and node generation",
              refreshed_b.get("ok") is True and root_new != root_old and node_new != node_old
              and root_a_before["ok"] is True and leaf_a_before["ok"] is True
              and root_a2_before["ok"] is True,
              {"refresh": refreshed_b, "rootOld": root_old, "nodeOld": node_old,
               "rootNew": root_new, "nodeNew": node_new})

        for label, reader, handle, installed in (
                ("installed", reader_a, handle_a, True),
                ("not-installed", reader_a2, handle_a2, False)):
            root_after = compact_result(reader.node_result(handle, summary=True))
            leaf_after = compact_result(reader.node_result(handle, query=orders_id, summary=True))
            root_full = compact_result(reader.node_result(handle))
            leaf_full = compact_result(reader.node_result(handle, query=orders_id))
            root_export_after = compact_result(reader.export(handle, generation=root_old))
            leaf_export_after = compact_result(reader.export(handle, query=orders_id, generation=node_old))
            root_text = json.dumps(root_full.get("rows")) if root_full.get("rows") else ""
            leaf_text = json.dumps(leaf_full.get("rows")) if leaf_full.get("rows") else ""
            check(f"S reviewed generation ({label}) stays verified with its old publication time after competing refresh",
                  root_after["ok"] is True and root_after["generation"] == root_old
                  and root_after["publishedAt"] == published_old
                  and has_verification(root_after["verification"], "verified", "not-read")
                  and leaf_after["ok"] is True and leaf_after["generation"] == node_old
                  and leaf_after["rowCount"] == node_rows
                  and leaf_after["publishedAt"] == published_old
                  and has_verification(leaf_after["verification"], "verified", "not-read")
                  and root_full["ok"] is True and "777.77" not in root_text
                  and len(root_full["rows"] or []) == 7
                  and has_verification(root_full["verification"], "verified", "read")
                  and leaf_full["ok"] is True and "777.77" not in leaf_text
                  and len(leaf_full["rows"] or []) == node_rows
                  and has_verification(leaf_full["verification"], "verified", "read"),
                  {"root": root_after, "leaf": leaf_after, "rootFull": root_text[:120], "leafFull": leaf_text[:120]})
            check(f"S reviewed generation ({label}) old reviewed exports keep old bytes and publication time",
                  root_export_after["ok"] is True and root_export_after["generation"] == root_old
                  and root_export_after["publishedAt"] == published_old
                  and "120.00" in (root_export_after.get("data") or "")
                  and "777.77" not in (root_export_after.get("data") or "")
                  and leaf_export_after["ok"] is True and leaf_export_after["generation"] == node_old
                  and leaf_export_after["publishedAt"] == published_old
                  and "120" in (leaf_export_after.get("data") or "")
                  and "777.77" not in (leaf_export_after.get("data") or ""),
                  {"root": root_export_after, "leaf": leaf_export_after})
        b_root = compact_result(reader_b.node_result(handle_b))
        b_leaf = compact_result(reader_b.node_result(handle_b, query=orders_id))
        b_root_text = json.dumps(b_root.get("rows"))
        b_leaf_text = json.dumps(b_leaf.get("rows"))
        check("S competing session reads its new generations as verified and refuses old substitution",
              b_root["ok"] is True and b_root["generation"] == root_new
              and b_root["publishedAt"] == published_new
              and has_verification(b_root["verification"], "verified", "read")
              and "777.77" in b_root_text
              and b_leaf["ok"] is True and b_leaf["generation"] == node_new
              and b_leaf["publishedAt"] == published_new
              and has_verification(b_leaf["verification"], "verified", "read")
              and "777.77" in b_leaf_text,
              {"root": b_root, "leaf": b_leaf})
    finally:
        reader_a.__exit__(None, None, None)
        reader_a2.__exit__(None, None, None)
        reader_b.__exit__(None, None, None)

    # A replaced/corrupt current receipt does not invalidate an already reviewed/pinned
    # session result, while a new session must fail closed instead of returning success.
    rf = ComposedFixture(mad, work, "S-receipt-replaced")
    rf.refresh()
    _, rf_inspect = rf.json(["inspect", rf.doc.name])
    rf_ids = {q["name"]: q["id"] for q in rf_inspect["document"]["queries"]}
    rf_orders = rf_ids["orders"]
    rf_root = rf.receipt["generation"]
    rf_node = rf.receipt["nodes"][str(rf_orders)]["generation"]
    rf_published = rf.receipt["publishedAt"]
    with ServeSession(rf) as held:
        opened = held.open(rf.doc)
        held_handle = (opened.get("result") or {}).get("handle")
        before_root = compact_result(held.node_result(held_handle, summary=True))
        before_leaf = compact_result(held.node_result(held_handle, query=rf_orders, summary=True))
        (rf.cache / "generation.json").write_text("{not valid json")
        after_root = compact_result(held.node_result(held_handle, summary=True))
        after_leaf = compact_result(held.node_result(held_handle, query=rf_orders, summary=True))
        after_root_export = compact_result(held.export(held_handle, generation=rf_root))
        after_leaf_export = compact_result(held.export(held_handle, query=rf_orders, generation=rf_node))
        check("S held reviewed generations stay verified after the current receipt is replaced",
              before_root["ok"] is True and before_leaf["ok"] is True
              and after_root["ok"] is True and after_root["generation"] == rf_root
              and after_root["publishedAt"] == rf_published
              and has_verification(after_root["verification"], "verified", "not-read")
              and after_leaf["ok"] is True and after_leaf["generation"] == rf_node
              and after_leaf["publishedAt"] == rf_published
              and has_verification(after_leaf["verification"], "verified", "not-read")
              and after_root_export["ok"] is True and after_root_export["publishedAt"] == rf_published
              and after_leaf_export["ok"] is True and after_leaf_export["publishedAt"] == rf_published,
              {"root": after_root, "leaf": after_leaf})
        with ServeSession(rf) as fresh:
            fresh_open = fresh.open(rf.doc)
            fresh_handle = (fresh_open.get("result") or {}).get("handle")
            fresh_summary = compact_result(fresh.node_result(fresh_handle, summary=True))
            fresh_full = compact_result(fresh.node_result(fresh_handle))
            sentinel = rf.destination("S-receipt-replaced.out")
            fresh_export = compact_result(fresh.export(fresh_handle, path=sentinel))
            check("S new session with corrupt current receipt fails closed and preserves destination",
                  fresh_open.get("ok") is True and fresh_summary["ok"] is False
                  and fresh_full["ok"] is False and fresh_summary.get("error") is not None
                  and fresh_export["ok"] is False and sentinel.read_bytes() == SENTINEL,
                  {"summary": fresh_summary, "full": fresh_full, "export": fresh_export})

    # Missing node generation association: healthy root verified; missing node refuses.
    mf = ComposedFixture(mad, work, "S-missing-node")
    mf.refresh()
    _, mf_inspect = mf.json(["inspect", mf.doc.name])
    mf_ids = {q["name"]: q["id"] for q in mf_inspect["document"]["queries"]}
    receipt = json.loads((mf.cache / "generation.json").read_text())
    receipt["nodes"] = {}
    (mf.cache / "generation.json").write_text(json.dumps(receipt, separators=(",", ":")))
    with ServeSession(mf) as serve:
        opened = serve.open(mf.doc)
        handle = (opened.get("result") or {}).get("handle")
        root_summary = compact_result(serve.node_result(handle, summary=True))
        leaf_summary = compact_result(serve.node_result(handle, query=mf_ids["orders"], summary=True))
        leaf_full = compact_result(serve.node_result(handle, query=mf_ids["orders"]))
        check("S missing node generation association: root verified, node refused without invalid success",
              root_summary["ok"] is True
              and has_verification(root_summary["verification"], "verified", "not-read")
              and leaf_summary["ok"] is False and leaf_full["ok"] is False
              and leaf_summary.get("error") is not None,
              {"root": root_summary, "leaf": leaf_summary, "full": leaf_full})

    # Confirmed invalid node generation: only that node refuses; root stays verified.
    inf = ComposedFixture(mad, work, "S-invalid-node")
    inf.refresh()
    _, inf_inspect = inf.json(["inspect", inf.doc.name])
    inf_ids = {q["name"]: q["id"] for q in inf_inspect["document"]["queries"]}
    inf.mutate_map(inf.node_map(str(inf_ids["orders"])),
                   lambda d: [d["columns"][key].__setitem__("dataPercision", 0)
                              for key in d["columnKeys"]
                              if "amount" in (d["columns"][key].get("identifier") or "")])
    with ServeSession(inf) as serve:
        opened = serve.open(inf.doc)
        handle = (opened.get("result") or {}).get("handle")
        root_summary = compact_result(serve.node_result(handle, summary=True))
        leaf_summary = compact_result(serve.node_result(handle, query=inf_ids["orders"], summary=True))
        check("S confirmed invalid node generation refuses with actionable error; root verified",
              root_summary["ok"] is True
              and has_verification(root_summary["verification"], "verified", "not-read")
              and leaf_summary["ok"] is False
              and (leaf_summary.get("error") or {}).get("code") == 4
              and "scale 0" in str((leaf_summary.get("error") or {}).get("message", "")),
              {"root": root_summary, "leaf": leaf_summary})

    # Legacy compatibility cache followed by a newer modern publication stays legacy.
    lf = build_fixture(mad, work, "S-legacy-competing", mutate=lambda x: x.strip_modern_metadata())
    legacy_generation = lf.result(["--summary"]).get("generation")
    with ServeSession(lf) as held:
        opened = held.open(lf.doc)
        handle = (opened.get("result") or {}).get("handle")
        before = compact_result(held.node_result(handle, summary=True))
        with ServeSession(lf) as publisher:
            pub_opened = publisher.open(lf.doc)
            pub_handle = (pub_opened.get("result") or {}).get("handle")
            refreshed = publisher.request("refresh", {"handle": pub_handle})
            after_b = compact_result(publisher.node_result(pub_handle, summary=True))
            check("S publisher session publishes a verified modern generation over legacy cache",
                  refreshed.get("ok") is True and (refreshed.get("result") or {}).get("published") is True
                  and after_b["ok"] is True
                  and has_verification(after_b["verification"], "verified", "not-read"),
                  {"refresh": refreshed, "summary": after_b})
        after = compact_result(held.node_result(handle, summary=True))
        check("S held legacy result remains legacy, not invalid, after a newer publication",
              before["ok"] is True and has_verification(before["verification"], "legacy", "not-read")
              and after["ok"] is True and after["generation"] == before["generation"]
              and after["publishedAt"] is None
              and has_verification(after["verification"], "legacy", "not-read"),
              {"before": before, "after": after})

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
    work = Path(args.work).resolve() if args.work else Path(tempfile.mkdtemp(prefix="mad-r10b-"))
    work.mkdir(parents=True, exist_ok=True)
    section_healthy(mad, work)
    section_schema(mad, work)
    section_physical(mad, work)
    section_r10a(mad, work)
    section_grouped(mad, work)
    section_query_scoped(mad, work)
    section_composition(mad, work)
    section_serve_verification_states(mad, work)
    print(f"\n{PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
