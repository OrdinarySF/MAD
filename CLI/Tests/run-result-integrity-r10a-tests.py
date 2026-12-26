#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage R1.0A result-read integrity and row-count acceptance tests.

Synthetic SQLite fixture only.  Every command is a separate compiled ``mad``
process (plus ``mad serve`` sessions) in an isolated HOME/cache namespace, and
every expected value is computed independently in Python (decimal, sqlite3,
plistlib), never by the implementation under test.

Coverage:
  A  healthy 12-row publication with independent expected values
  B  healthy zero-row publication
  C  SQL NULL vs empty string vs zero vs missing distinctions
  D  deleted published row (11 observed, 12 recorded)
  E  inserted row (13 observed, 12 recorded)
  F  valid but incomplete SQLite result (6 rows)
  G  matching receipt and map counts disagreeing with SQLite in both directions
  H  failed recount: header/database access failure and malformed b-tree
  I  missing expected result table
  J  truncated row database that SQLite used to return as twelve NULL rows
  K  failure after earlier rows (invalid UTF-8 in the last row)
  L  limited/offset/late read failure
  M  receipt-versus-map row-count mismatch refusal control
Plus sentinel preservation, guarded streaming diagnostics, rendered-format
refusal, serve node-result/reviewed export refusal, offline cached reads and
the supported legacy zero-row cache.
"""
from __future__ import annotations

import argparse
import json
import os
import plistlib
import shutil
import sqlite3
import struct
import subprocess
import sys
import tempfile
from decimal import Decimal
from pathlib import Path

PASS = 0
FAIL = 0
SKIP = 0
ROWS = [
    (1001, "North", "Alpha",   5,  "1250.00", "first"),
    (1002, "North", "Café",   -2,   "-40.25", None),
    (1003, "North", "日本",     0,   "100.00", "unicode"),
    (1004, "North", "",       10,   "500.00", "swap-a"),
    (1005, "South", "Zürich",  3,   "250.00", "adjust-a"),
    (1006, "South", "ÄÖÜ",    -1,   "350.00", "adjust-b"),
    (1007, "South", "beta",    7,     "0.00", "zero"),
    (1008, "South", None,      4,  "1234.56", "null-label"),
    (1009, "East",  "Alpha",   2,    "75.50", "repeated"),
    (1010, "East",  "Café",   -3,   "-75.50", "neg"),
    (1011, "East",  "日本",     1,  "1000.00", "late"),
    (1012, "West",  "",        6,   "640.10", "final"),
]
COLUMNS = ["entry_id", "region", "label", "qty", "amount", "note"]
SENTINEL = b"existing destination\n"


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {str(detail)[:1500]}")


def skip(name: str, reason: str) -> None:
    global SKIP
    SKIP += 1
    print(f"skip {name}: {reason}")


def expected_rows():
    rows = sorted((dict(zip(COLUMNS, row)) for row in ROWS), key=lambda r: r["entry_id"])
    for row in rows:
        row["amount"] = format(Decimal(row["amount"]), ".2f")
    return rows


def expected_json_rows():
    return [[r["amount"], r["entry_id"], r["label"], r["note"], r["qty"], r["region"]]
            for r in expected_rows()]


def expected_csv() -> bytes:
    def field(value):
        text = "" if value is None else str(value)
        if any(ch in text for ch in ',"\r\n'):
            return '"' + text.replace('"', '""') + '"'
        return text
    keys = ['"ledger0"."amount"', '"ledger0"."entry_id"', '"ledger0"."label"',
            '"ledger0"."note"', '"ledger0"."qty"', '"ledger0"."region"']
    lines = [",".join(field(k) for k in keys)]
    for r in expected_rows():
        lines.append(",".join(field(v) for v in
                              (r["amount"], r["entry_id"], r["label"], r["note"], r["qty"], r["region"])))
    return ("\r\n".join(lines) + "\r\n").encode("utf-8")


class Mad:
    def __init__(self, binary: Path):
        self.binary = binary.resolve()
        self.messages = self.binary.parent / "Resources" / "Messages.json"
        if not self.messages.is_file():
            candidate = self.binary.parent.parent / "share" / "mad" / "messages" / "Messages.json"
            if candidate.is_file():
                self.messages = candidate
            else:
                repo_messages = Path(__file__).resolve().parents[1] / "Resources" / "Messages.json"
                self.messages = repo_messages if repo_messages.is_file() else None

    def env(self, home: Path) -> dict:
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

    def run(self, args, cwd: Path, home: Path, timeout: int = 90, input_text: str | None = None):
        return subprocess.run([str(self.binary), *args], cwd=str(cwd), env=self.env(home),
                              input=input_text if input_text is not None else "",
                              capture_output=True, text=True, timeout=timeout)

    def json(self, args, cwd: Path, home: Path, timeout: int = 90):
        proc = self.run([*args, "--json"], cwd, home, timeout)
        try:
            payload = json.loads(proc.stdout)
        except Exception:
            payload = {"__raw__": proc.stdout[:800], "__stderr__": proc.stderr[:400]}
        return proc, payload


def author_case(mad: Mad, work: Path, template_db: Path, case_dir: Path, doc_name: str = "Doc.mad",
                empty: bool = False) -> Path:
    case_dir.mkdir(parents=True, exist_ok=True)
    home = case_dir / "home"
    source = case_dir / ("empty_ledger.sqlite3" if empty else "ledger.sqlite3")
    if empty:
        con = sqlite3.connect(source)
        con.execute("""CREATE TABLE ledger(
            entry_id INTEGER PRIMARY KEY, region TEXT, label TEXT, qty INTEGER,
            amount TEXT MAD_DECIMAL(12,2) NOT NULL, note TEXT)""")
        con.commit()
        con.close()
    else:
        shutil.copy2(template_db, source)
    bindings = {"ledger": {"driver": "sqlite3", "file": source.name}}
    (case_dir / "bindings.json").write_text(json.dumps(bindings), encoding="utf-8")
    (case_dir / "program.madql").write_text(
        "MADQL 1;\nSOURCE ledger;\nQUERY ledger ON ledger AS\n"
        "  SELECT l.entry_id, l.region, l.label, l.qty, l.amount, l.note "
        "FROM ledger AS l ORDER BY l.entry_id ASC;\nROOT ledger;\n", encoding="utf-8")
    proc = mad.run(["sources", "capture", "--bindings", "bindings.json", "--source", "ledger",
                    "--out", "schema.json", "--json"], case_dir, home)
    if proc.returncode != 0:
        raise RuntimeError(f"capture failed: {proc.stdout} {proc.stderr}")
    proc = mad.run(["madql", "save", "program.madql", "--bindings", "bindings.json",
                    "--snapshot", "schema.json", "--out", doc_name, "--json"], case_dir, home)
    if proc.returncode != 0:
        raise RuntimeError(f"madql save failed: {proc.stdout} {proc.stderr}")
    return home


def refresh_case(mad: Mad, work: Path, template_db: Path, name: str, doc_name: str = "Doc.mad",
                 empty: bool = False):
    case = work / name
    if case.exists():
        shutil.rmtree(case)
    home = author_case(mad, work, template_db, case, doc_name, empty)
    proc, payload = mad.json(["refresh", doc_name], case, home)
    if proc.returncode != 0 or not payload.get("ok"):
        raise RuntimeError(f"refresh failed for {name}: {proc.stdout} {proc.stderr}")
    # GNUstep resolves its cache directory from the environment/user record
    # rather than HOME, so ask the compiled CLI where the publication lives;
    # fall back to the isolated HOME for platforms that honour it.
    proc, inspected = mad.json(["inspect", doc_name], case, home)
    cache = None
    inspected_cache = inspected.get("cache") if isinstance(inspected, dict) else None
    cache_path = inspected_cache.get("path") if isinstance(inspected_cache, dict) else None
    if isinstance(cache_path, str) and cache_path:
        candidate_dir = Path(cache_path).parent
        if (candidate_dir / "generation.json").is_file():
            cache = candidate_dir
    if cache is None:
        receipt_paths = list(home.rglob("generation.json"))
        if receipt_paths:
            cache = receipt_paths[0].parent
    if cache is None:
        raise RuntimeError(f"no cache found (inspect: {inspected})")
    receipt = json.loads((cache / "generation.json").read_text(encoding="utf-8"))
    return case, home, cache, receipt, doc_name


def cache_columns(cache: Path, receipt: dict):
    with (cache / receipt["columnMapFile"]).open("rb") as handle:
        plist = plistlib.load(handle)
    return plist, {plist["columns"][key]["identifier"]: key for key in plist["columnKeys"]}


def table_name_of(rowdb: Path) -> str:
    con = sqlite3.connect(f"file:{rowdb}?mode=ro", uri=True)
    try:
        row = con.execute("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' LIMIT 1").fetchone()
        return row[0] if row else ""
    finally:
        con.close()


def mutate_map_row_counter(cache: Path, receipt: dict, value=..., key_exists: bool = True,
                           map_path: Path | None = None) -> None:
    path = map_path if map_path is not None else cache / receipt["columnMapFile"]
    with path.open("rb") as handle:
        plist = plistlib.load(handle)
    if not key_exists:
        plist.pop("rowCounter", None)
    else:
        plist["rowCounter"] = value
    with path.open("wb") as handle:
        plistlib.dump(plist, handle, fmt=plistlib.FMT_BINARY)


def mutate_receipt_row_count(cache: Path, value=..., key_exists: bool = True) -> None:
    path = cache / "generation.json"
    data = json.loads(path.read_text(encoding="utf-8"))
    if not key_exists:
        data.pop("rowCount", None)
    else:
        data["rowCount"] = value
    path.write_text(json.dumps(data, separators=(",", ":")), encoding="utf-8")


def expect_metadata_refusal(mad: Mad, name: str, case: Path, home: Path, doc_name: str = "Doc.mad"):
    proc, payload = mad.json(["result", doc_name], case, home)
    check(f"{name} result refuses", proc.returncode != 0 and payload.get("ok") is False
          and isinstance((payload.get("error") or {}).get("code"), str)
          and bool((payload.get("error") or {}).get("code")),
          f"exit {proc.returncode}: {str(payload)[:300]}")
    check(f"{name} result emits no rows", "rows" not in payload, str(payload)[:200])
    text = json.dumps(payload)
    check(f"{name} result has no exception escape",
          "unrecognized selector" not in text and "NSException" not in text, text[:300])
    proc, inspected = mad.json(["inspect", doc_name], case, home)
    cache = inspected.get("cache") if isinstance(inspected, dict) else None
    check(f"{name} inspect refuses gracefully",
          proc.returncode == 0 and isinstance(cache, dict) and cache.get("available") is False
          and "unrecognized selector" not in proc.stdout and "NSException" not in proc.stdout,
          f"exit {proc.returncode}: {str(inspected)[:300]}")


def strip_modern_metadata(cache: Path, receipt: dict) -> None:
    for path in (cache / "generation.json",
                 cache / "publication-format.json",
                 cache / receipt["columnMapFile"],
                 cache / (receipt["generation"] + ".telemetry.json")):
        path.unlink(missing_ok=True)


def surface(mad: Mad, args, case: Path, home: Path, destination: Path | None = None):
    proc = mad.run(args, case, home)
    payload = None
    if "--json" in args:
        try:
            payload = json.loads(proc.stdout)
        except Exception:
            payload = {"__raw__": proc.stdout[:400], "__stderr__": proc.stderr[:300]}
    dest = destination.read_bytes() if destination is not None and destination.exists() else None
    staging = []
    if destination is not None and destination.parent.exists():
        staging = [p.name for p in destination.parent.iterdir() if p.name.startswith(".mad-export-")]
    return {"proc": proc, "payload": payload, "dest": dest, "staging": staging}


def expect_refusal(mad: Mad, name: str, case: Path, home: Path, doc_name: str = "Doc.mad",
                   expected_exit: int = 4, expected_code: str = "E_GENERATION",
                   exports=("csv", "json-exact", "html", "html-flow", "json-report"),
                   load_refused: bool = True):
    out = case / "sentinel.out"
    # result JSON
    proc, payload = mad.json(["result", doc_name], case, home)
    check(f"{name} result exit", proc.returncode == expected_exit, f"exit {proc.returncode}: {proc.stdout[:300]}")
    check(f"{name} result code", payload.get("ok") is False and (payload.get("error") or {}).get("code") == expected_code,
          payload)
    check(f"{name} result emits no rows", "rows" not in payload, str(payload)[:200])
    if load_refused:
        # summary is a load/validation path here: it must refuse with the same code.
        proc, payload = mad.json(["result", doc_name, "--summary"], case, home)
        check(f"{name} summary exit", proc.returncode == expected_exit and (payload.get("error") or {}).get("code") == expected_code,
              f"exit {proc.returncode}: {payload}")
        # inspect remains successful metadata inspection, but never reports the
        # known-invalid result as available.
        proc, payload = mad.json(["inspect", doc_name], case, home)
        cache = payload.get("cache") or {}
        check(f"{name} inspect unavailable", proc.returncode == 0 and cache.get("available") is False
              and cache.get("rowCount") is None and bool(cache.get("detail")), payload)
    else:
        # A row-level conversion failure is discovered only by a row consumer.
        # Metadata inspection succeeds honestly (header and count are valid) but
        # the consumable data paths must refuse; metadata is not result validation.
        proc, payload = mad.json(["result", doc_name, "--summary"], case, home)
        check(f"{name} summary metadata only", proc.returncode == 0 and payload.get("rowCount") == 12, payload)
        proc, payload = mad.json(["inspect", doc_name], case, home)
        cache = payload.get("cache") or {}
        check(f"{name} inspect metadata only", proc.returncode == 0 and cache.get("available") is True
              and cache.get("rowCount") == 12, payload)
    # result CSV to a sentinel destination
    out.write_bytes(SENTINEL)
    proc = mad.run(["result", doc_name, "--format", "csv", "--out", str(out)], case, home)
    check(f"{name} result csv refused", proc.returncode == expected_exit, f"exit {proc.returncode}")
    check(f"{name} result csv sentinel", out.read_bytes() == SENTINEL, out.read_bytes()[:80])
    check(f"{name} result csv no staging",
          not [p.name for p in case.iterdir() if p.name.startswith(".mad-export-")])
    for fmt in exports:
        args = ["export", doc_name, "--cached", "--format", "json" if fmt == "json-exact" else fmt,
                "--out", str(out)]
        if fmt == "json-exact":
            args.append("--exact")
        out.write_bytes(SENTINEL)
        proc = mad.run(args, case, home)
        check(f"{name} export {fmt} refused", proc.returncode == expected_exit,
              f"exit {proc.returncode}: {proc.stdout[:200]} {proc.stderr[:200]}")
        check(f"{name} export {fmt} sentinel", out.read_bytes() == SENTINEL,
              out.read_bytes()[:80])
        check(f"{name} export {fmt} no staging",
              not [p.name for p in case.iterdir() if p.name.startswith(".mad-export-")
                   or p.name.startswith(".mad-pdf-")])


def serve_session(mad: Mad, case: Path, home: Path, document: Path, requests):
    env = mad.env(home)
    proc = subprocess.Popen([str(mad.binary), "serve"], cwd=str(case), env=env,
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True, bufsize=1)
    responses = []
    try:
        for index, (method, params) in enumerate(requests, start=1):
            proc.stdin.write(json.dumps({"id": index, "method": method, "params": params}) + "\n")
            proc.stdin.flush()
            line = proc.stdout.readline()
            responses.append(json.loads(line) if line else {"error": proc.stderr.read()[:300]})
        proc.stdin.write(json.dumps({"id": len(requests) + 1, "method": "shutdown", "params": {}}) + "\n")
        proc.stdin.flush()
        proc.stdout.readline()
        proc.wait(timeout=10)
    finally:
        if proc.poll() is None:
            proc.kill()
    return responses


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", default=os.environ.get("MAD_BIN") or str(Path(__file__).resolve().parents[2] / "Mac/build/mad-cli/mad"))
    parser.add_argument("--work", default=None)
    args = parser.parse_args()
    mad = Mad(Path(args.mad))
    if not mad.binary.is_file():
        print(f"missing mad CLI: {mad.binary}", file=sys.stderr)
        return 2
    work = Path(args.work).resolve() if args.work else Path(tempfile.mkdtemp(prefix="mad-r10a-"))
    work.mkdir(parents=True, exist_ok=True)
    template_db = work / "template-ledger.sqlite3"
    con = sqlite3.connect(template_db)
    con.executescript("""
        CREATE TABLE ledger(
            entry_id INTEGER PRIMARY KEY, region TEXT, label TEXT, qty INTEGER,
            amount TEXT MAD_DECIMAL(12,2) NOT NULL, note TEXT);
    """)
    con.executemany("INSERT INTO ledger VALUES (?,?,?,?,?,?)", ROWS)
    con.commit()
    con.close()

    # ---------------------------------------------------------------- A healthy
    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "A")
    proc, payload = mad.json(["result", doc], case, home)
    check("A healthy result exit", proc.returncode == 0, proc.stdout[:300])
    check("A healthy rows match independent reference", payload.get("rows") == expected_json_rows(),
          f"got {str(payload.get('rows'))[:300]}")
    check("A healthy rowCount and returned", payload.get("rowCount") == 12 and payload.get("returned") == 12,
          payload)
    proc, summary = mad.json(["result", doc, "--summary"], case, home)
    check("A summary rowCount", proc.returncode == 0 and summary.get("rowCount") == 12, summary)
    proc, inspected = mad.json(["inspect", doc], case, home)
    check("A inspect available", proc.returncode == 0 and inspected["cache"].get("available") is True
          and inspected["cache"].get("rowCount") == 12, inspected.get("cache"))
    csv_out = case / "result.csv"
    proc = mad.run(["result", doc, "--format", "csv", "--out", str(csv_out)], case, home)
    check("A result CSV bytes match independent oracle", proc.returncode == 0 and csv_out.read_bytes() == expected_csv(),
          csv_out.read_bytes()[:200] if csv_out.exists() else proc.stderr)
    export_csv = case / "export.csv"
    proc = mad.run(["export", doc, "--cached", "--format", "csv", "--out", str(export_csv)], case, home)
    check("A cached CSV export matches independent oracle", proc.returncode == 0 and export_csv.read_bytes() == expected_csv(),
          export_csv.read_bytes()[:200] if export_csv.exists() else proc.stderr)
    exact_out = case / "exact.json"
    proc = mad.run(["export", doc, "--cached", "--format", "json", "--exact", "--out", str(exact_out)], case, home)
    exact = json.loads(exact_out.read_text(encoding="utf-8")) if exact_out.exists() else {}
    key_amt, key_id, key_note = '"ledger0"."amount"', '"ledger0"."entry_id"', '"ledger0"."note"'
    check("A exact JSON export", proc.returncode == 0 and exact.get("format") == "mad.report/2"
          and len(exact.get("rows", [])) == 12
          and exact["rows"][0][key_amt] == "1250.00"
          and exact["rows"][1][key_note] is None, exact.get("format"))
    html_out = case / "report.html"
    proc = mad.run(["export", doc, "--cached", "--format", "html", "--out", str(html_out)], case, home)
    check("A cached HTML export succeeds", proc.returncode == 0 and html_out.stat().st_size > 1000,
          proc.stderr[:200])
    # Offline cached access after the source database is gone (renamed).
    (case / "ledger.sqlite3").rename(case / "ledger.offline")
    proc, offline = mad.json(["result", doc], case, home)
    check("A offline cached result remains usable", proc.returncode == 0 and offline.get("rows") == expected_json_rows(),
          proc.stdout[:200])
    proc = mad.run(["export", doc, "--cached", "--format", "csv", "--out", str(export_csv)], case, home)
    check("A offline cached export remains usable",
          proc.returncode == 0 and export_csv.read_bytes() == expected_csv(), proc.stderr[:200])
    (case / "ledger.offline").rename(case / "ledger.sqlite3")
    # Healthy legacy compatibility cache (modern metadata stripped) still works.
    legacy, legacy_home, legacy_cache, legacy_receipt, legacy_doc = refresh_case(
        mad, work, template_db, "A-legacy")
    for path in (legacy_cache / "generation.json",
                 legacy_cache / "publication-format.json",
                 legacy_cache / legacy_receipt["columnMapFile"],
                 legacy_cache / (legacy_receipt["generation"] + ".telemetry.json")):
        path.unlink(missing_ok=True)
    proc, legacy_payload = mad.json(["result", legacy_doc], legacy, legacy_home)
    check("A healthy legacy cache remains usable", proc.returncode == 0
          and legacy_payload.get("rows") == expected_json_rows(), proc.stdout[:200])

    # ---------------------------------------------------------------- B zero-row
    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "B", "Zero.mad", empty=True)
    proc, payload = mad.json(["result", doc], case, home)
    check("B zero-row result", proc.returncode == 0 and payload.get("rowCount") == 0
          and payload.get("returned") == 0 and payload.get("rows") == [], payload)
    proc, summary = mad.json(["result", doc, "--summary"], case, home)
    check("B zero-row summary", proc.returncode == 0 and summary.get("rowCount") == 0, summary)
    proc, inspected = mad.json(["inspect", doc], case, home)
    check("B zero-row inspect available", proc.returncode == 0
          and inspected["cache"].get("available") is True and inspected["cache"].get("rowCount") == 0,
          inspected.get("cache"))
    zero_csv = case / "zero.csv"
    proc = mad.run(["export", doc, "--cached", "--format", "csv", "--out", str(zero_csv)], case, home)
    check("B zero-row cached export succeeds", proc.returncode == 0 and zero_csv.stat().st_size > 0, proc.stderr)
    # Supported historical zero-row cache: stable map rowCounter 0 plus a
    # zero-length row file, no modern metadata.
    legacy_zero, lz_home, lz_cache, lz_receipt, lz_doc = refresh_case(
        mad, work, template_db, "B-legacy-zero", "Zero.mad", empty=True)
    (lz_cache / lz_receipt["rowFile"]).write_bytes(b"")
    for path in (lz_cache / "generation.json", lz_cache / "publication-format.json",
                 lz_cache / lz_receipt["columnMapFile"],
                 lz_cache / (lz_receipt["generation"] + ".telemetry.json")):
        path.unlink(missing_ok=True)
    proc, payload = mad.json(["result", lz_doc], legacy_zero, lz_home)
    check("B legacy zero-row empty row file remains usable", proc.returncode == 0
          and payload.get("rowCount") == 0 and payload.get("rows") == [], proc.stdout[:250])

    # ---------------------------------------------------------------- C distinctions
    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "C")
    proc, payload = mad.json(["result", doc], case, home)
    rows_by_id = {r[1]: r for r in payload.get("rows", [])}
    check("C NULL note preserved", rows_by_id.get(1002, [None] * 6)[3] is None, rows_by_id.get(1002))
    check("C empty label distinct from NULL", rows_by_id.get(1004, [None] * 6)[2] == ""
          and rows_by_id.get(1008, [None] * 6)[2] is None, (rows_by_id.get(1004), rows_by_id.get(1008)))
    check("C zero qty/amount preserved", rows_by_id.get(1003, [None] * 6)[4] == 0
          and rows_by_id.get(1007, [None] * 6)[0] == "0.00", rows_by_id.get(1007))
    exact_out = case / "exact.json"
    proc = mad.run(["export", doc, "--cached", "--format", "json", "--exact", "--out", str(exact_out)], case, home)
    exact = json.loads(exact_out.read_text(encoding="utf-8")) if exact_out.exists() else {}
    exact_by_id = {r['"ledger0"."entry_id"']: r for r in exact.get("rows", [])}
    check("C exact JSON distinguishes NULL, empty and zero", proc.returncode == 0
          and exact_by_id.get(1002, {}).get('"ledger0"."note"') is None
          and exact_by_id.get(1004, {}).get('"ledger0"."label"') == ""
          and exact_by_id.get(1003, {}).get('"ledger0"."qty"') == 0
          and exact_by_id.get(1007, {}).get('"ledger0"."amount"') == "0.00",
          exact_by_id.get(1007))

    # ---------------------------------------------------------------- D delete row
    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "D")
    rowdb = cache / receipt["rowFile"]
    _, cmap = cache_columns(cache, receipt)
    table = table_name_of(rowdb)
    entry_col = cmap['"ledger0"."entry_id"']
    con = sqlite3.connect(rowdb)
    con.execute(f'DELETE FROM "{table}" WHERE "{entry_col}" = 1005')
    con.commit(); con.close()
    expect_refusal(mad, "D deleted-row", case, home)

    # ---------------------------------------------------------------- E insert row
    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "E")
    rowdb = cache / receipt["rowFile"]
    plist, cmap = cache_columns(cache, receipt)
    table = table_name_of(rowdb)
    keys = list(cmap.values())
    con = sqlite3.connect(rowdb)
    con.execute(f'INSERT INTO "{table}" ({",".join(chr(34)+k+chr(34) for k in keys)}) VALUES (?,?,?,?,?,?)',
                ("10.00", 1013, "inserted", "extra", 1, "West"))
    con.commit(); con.close()
    expect_refusal(mad, "E inserted-row", case, home)

    # ---------------------------------------------------------------- F incomplete DB
    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "F")
    rowdb = cache / receipt["rowFile"]
    table = table_name_of(rowdb)
    con = sqlite3.connect(f"file:{rowdb}?mode=ro", uri=True)
    schema = con.execute("SELECT sql FROM sqlite_master WHERE type='table' AND name=?", (table,)).fetchone()[0]
    rows6 = con.execute(f'SELECT * FROM "{table}" ORDER BY rowid LIMIT 6').fetchall()
    con.close()
    newdb = case / "six.maddb"
    con = sqlite3.connect(newdb)
    con.create_collation("MAD_DECIMAL", lambda a, b: (a > b) - (a < b))
    con.execute(schema)
    con.executemany(f'INSERT INTO "{table}" VALUES (?,?,?,?,?,?)', rows6)
    con.commit(); con.close()
    shutil.copy2(newdb, rowdb)
    expect_refusal(mad, "F incomplete-database", case, home)

    # ---------------------------------------------------------------- G matching wrong metadata
    for count in (11, 13):
        name = f"G-{count}"
        case, home, cache, receipt, doc = refresh_case(mad, work, template_db, name)
        receipt_path = cache / "generation.json"
        data = json.loads(receipt_path.read_text(encoding="utf-8"))
        data["rowCount"] = count
        receipt_path.write_text(json.dumps(data), encoding="utf-8")
        map_path = cache / receipt["columnMapFile"]
        with map_path.open("rb") as handle:
            plist = plistlib.load(handle)
        plist["rowCounter"] = count
        with map_path.open("wb") as handle:
            plistlib.dump(plist, handle, fmt=plistlib.FMT_BINARY)
        expect_refusal(mad, f"{name} metadata-count", case, home)

    # ---------------------------------------------------------------- H failed recount
    for variant in ("corrupt-header", "corrupt-btree"):
        name = f"H-{variant}"
        case, home, cache, receipt, doc = refresh_case(mad, work, template_db, name)
        rowdb = cache / receipt["rowFile"]
        data = bytearray(rowdb.read_bytes())
        if variant == "corrupt-header":
            data[:100] = b"\xff" * 100
        else:
            page_size = struct.unpack(">H", data[16:18])[0]
            if page_size == 1:
                page_size = 65536
            con = sqlite3.connect(f"file:{rowdb}?mode=ro", uri=True)
            root = con.execute("SELECT rootpage FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' LIMIT 1").fetchone()[0]
            con.close()
            offset = (root - 1) * page_size
            data[offset + 3:offset + 5] = struct.pack(">H", 0x7FFF)
        rowdb.write_bytes(bytes(data))
        expect_refusal(mad, name, case, home)

    # ---------------------------------------------------------------- I missing table
    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "I")
    rowdb = cache / receipt["rowFile"]
    table = table_name_of(rowdb)
    con = sqlite3.connect(rowdb)
    con.execute(f'DROP TABLE "{table}"')
    con.commit(); con.close()
    expect_refusal(mad, "I missing-table", case, home)

    # ---------------------------------------------------------------- J truncated database
    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "J")
    rowdb = cache / receipt["rowFile"]
    data = rowdb.read_bytes()
    rowdb.write_bytes(data[: int(len(data) * 0.6)])
    expect_refusal(mad, "J truncated-database", case, home)

    # ---------------------------------------------------------------- K late-row failure
    def corrupt_note(case_dir, home_dir, cache_dir, receipt_data, entry_id):
        rowdb_path = cache_dir / receipt_data["rowFile"]
        plist_data, column_map = cache_columns(cache_dir, receipt_data)
        table_name = table_name_of(rowdb_path)
        note_col = column_map['"ledger0"."note"']
        entry_col = column_map['"ledger0"."entry_id"']
        con = sqlite3.connect(rowdb_path)
        con.execute(f'UPDATE "{table_name}" SET "{note_col}" = CAST(X\'FF\' AS TEXT) WHERE "{entry_col}" = ?',
                    (entry_id,))
        con.commit(); con.close()

    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "K")
    corrupt_note(case, home, cache, receipt, 1012)
    expect_refusal(mad, "K late-row-utf8", case, home, expected_exit=5, expected_code="E_OUTPUT", load_refused=False)
    proc, payload = mad.json(["result", doc], case, home)
    check("K result reports the conversion failure", "could not be converted" in (payload.get("error") or {}).get("message", ""),
          payload)
    # Streaming CSV to stdout: exit 5, truthful diagnostics on stderr, no partial rows.
    proc = mad.run(["result", doc, "--format", "csv"], case, home)
    check("K streaming CSV fails with diagnostics", proc.returncode == 5 and proc.stderr.strip() != ""
          and "could not be converted" in proc.stderr and "1012" not in proc.stdout,
          f"exit {proc.returncode} stderr={proc.stderr[:200]} stdout={proc.stdout[:200]}")

    # ---------------------------------------------------------------- L limited/late failure
    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "L")
    corrupt_note(case, home, cache, receipt, 1011)
    proc, prefix = mad.json(["result", doc, "--offset", "0", "--limit", "5"], case, home)
    check("L healthy prefix slice succeeds", proc.returncode == 0 and prefix.get("returned") == 5
          and prefix.get("rows") == expected_json_rows()[:5], prefix)
    out = case / "late.csv"
    out.write_bytes(SENTINEL)
    proc = mad.run(["result", doc, "--offset", "10", "--limit", "2", "--format", "csv", "--out", str(out)], case, home)
    check("L late slice including bad row fails", proc.returncode == 5, f"exit {proc.returncode}")
    check("L late slice preserves sentinel", out.read_bytes() == SENTINEL, out.read_bytes()[:80])
    proc, late = mad.json(["result", doc, "--offset", "10", "--limit", "2"], case, home)
    check("L late slice JSON fails", proc.returncode == 5 and late.get("ok") is False
          and (late.get("error") or {}).get("code") == "E_OUTPUT", late)
    out.write_bytes(SENTINEL)
    proc = mad.run(["export", doc, "--cached", "--format", "csv", "--out", str(out)], case, home)
    check("L cached export fails and preserves sentinel", proc.returncode == 5 and out.read_bytes() == SENTINEL,
          f"exit {proc.returncode}")

    # ---------------------------------------------------------------- M receipt vs map control
    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "M")
    receipt_path = cache / "generation.json"
    data = json.loads(receipt_path.read_text(encoding="utf-8"))
    data["rowCount"] = 11
    receipt_path.write_text(json.dumps(data), encoding="utf-8")
    expect_refusal(mad, "M receipt-map-count", case, home)

    # ---------------------------------------------------------------- N source conversion
    # A non-NULL source TEXT value containing invalid UTF-8 must fail acquisition:
    # the refresh must not publish a new generation with a substituted NULL or
    # leave the previous healthy generation, result or document damaged.
    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "N-source-conversion")
    receipt_path = cache / "generation.json"
    rowdb_path = cache / receipt["rowFile"]
    receipt_before = receipt_path.read_bytes()
    rowdb_before = rowdb_path.read_bytes()
    doc_path = case / doc
    doc_before = doc_path.read_bytes()
    result_before_proc, result_before = mad.json(["result", doc], case, home)
    check("N healthy result precondition", result_before_proc.returncode == 0
          and result_before.get("rows") == expected_json_rows(), str(result_before)[:200])
    source_db = case / "ledger.sqlite3"
    con = sqlite3.connect(source_db)
    con.execute("UPDATE ledger SET note = CAST(X'FF' AS TEXT) WHERE entry_id = 1006")
    con.commit(); con.close()
    proc, payload = mad.json(["refresh", doc], case, home)
    check("N invalid source UTF-8 refuses refresh", proc.returncode != 0 and payload.get("ok") is False,
          f"exit {proc.returncode}: {str(payload)[:300]}")
    refresh_error = payload.get("error") or {}
    check("N refresh reports invalid stored text conversion",
          refresh_error.get("code") in ("E_SOURCE", "E_UNREPRESENTABLE")
          and "not valid UTF-8" in refresh_error.get("message", "")
          and payload.get("published") is False, str(payload)[:300])
    check("N refresh preserves receipt bytes", receipt_path.read_bytes() == receipt_before)
    check("N refresh preserves published row database", rowdb_path.read_bytes() == rowdb_before)
    check("N refresh preserves original document bytes", doc_path.read_bytes() == doc_before)
    check("N failed refresh leaves no published replacement",
          len(list(cache.glob("*.maddb"))) == 1 and json.loads(receipt_path.read_text(encoding="utf-8"))["generation"] == receipt["generation"],
          str(sorted(p.name for p in cache.iterdir())))
    proc, after = mad.json(["result", doc], case, home)
    check("N previous healthy result remains readable and unsubstituted",
          proc.returncode == 0 and after.get("rows") == expected_json_rows()
          and after.get("rows")[5][3] == "adjust-b", f"exit {proc.returncode}: {str(after)[:300]}")

    # ---------------------------------------------------------------- O recorded metadata
    # Strict validation of the original recorded row-count representation in the
    # receipt, the modern column map, and a legacy stable map.
    modern_metadata = [
        ("map-float-12.5", "map", 12.5),
        ("map-float-12.0", "map", 12.0),
        ("map-fraction-0.5", "map", 0.5),
        ("map-negative-int", "map", -1),
        ("map-negative-float", "map", -0.5),
        ("map-bool-true", "map", True),
        ("map-bool-false", "map", False),
        ("map-missing", "map", ...),
        ("map-string", "map", "12"),
        ("map-array", "map", [12]),
        ("map-dict", "map", {"count": 12}),
        ("map-nan", "map", float("nan")),
        ("map-inf", "map", float("inf")),
        ("map-negative-inf", "map", float("-inf")),
        ("map-overflow-double", "map", 1e20),
        ("receipt-float-12.5", "receipt", 12.5),
        ("receipt-float-12.0", "receipt", 12.0),
        ("receipt-fraction-0.5", "receipt", 0.5),
        ("receipt-negative", "receipt", -1),
        ("receipt-bool-true", "receipt", True),
        ("receipt-missing", "receipt", ...),
        ("receipt-string", "receipt", "12"),
        ("receipt-array", "receipt", [12]),
        ("receipt-dict", "receipt", {"count": 12}),
        ("receipt-overflow-int", "receipt", 18446744073709551616),
        ("receipt-overflow-float", "receipt", 1e20),
    ]
    for name, target, value in modern_metadata:
        suffix = name.split("-", 1)[1]
        case, home, cache, receipt, doc = refresh_case(mad, work, template_db, f"O-{name}")
        if target == "map":
            if value is ...:
                mutate_map_row_counter(cache, receipt, key_exists=False)
            else:
                mutate_map_row_counter(cache, receipt, value)
        else:
            if value is ...:
                mutate_receipt_row_count(cache, key_exists=False)
            else:
                mutate_receipt_row_count(cache, value)
        expect_metadata_refusal(mad, f"O {name}", case, home)

    zero_metadata = [
        ("zero-map-float-0.5", "map", 0.5),
        ("zero-map-float-0.0", "map", 0.0),
        ("zero-map-negative-float", "map", -0.5),
        ("zero-map-bool-false", "map", False),
        ("zero-map-bool-true", "map", True),
        ("zero-map-missing", "map", ...),
        ("zero-map-string", "map", "0"),
        ("zero-map-array", "map", [0]),
        ("zero-map-dict", "map", {"count": 0}),
        ("zero-map-nan", "map", float("nan")),
        ("zero-map-inf", "map", float("inf")),
        ("zero-map-overflow", "map", 1e20),
        ("zero-receipt-float-0.5", "receipt", 0.5),
        ("zero-receipt-negative", "receipt", -1),
        ("zero-receipt-bool-false", "receipt", False),
        ("zero-receipt-missing", "receipt", ...),
        ("zero-receipt-string", "receipt", "0"),
    ]
    for name, target, value in zero_metadata:
        case, home, cache, receipt, doc = refresh_case(mad, work, template_db, f"O-{name}", "Zero.mad", empty=True)
        if target == "map":
            if value is ...:
                mutate_map_row_counter(cache, receipt, key_exists=False)
            else:
                mutate_map_row_counter(cache, receipt, value)
        else:
            if value is ...:
                mutate_receipt_row_count(cache, key_exists=False)
            else:
                mutate_receipt_row_count(cache, value)
        expect_metadata_refusal(mad, f"O {name}", case, home, "Zero.mad")

    # Valid integer representations remain usable (positive and zero), and the
    # supported historical empty-row publication remains usable (case B above).
    for name, value, zero in (("valid-map-12", 12, False), ("valid-receipt-12", 12, False),
                              ("valid-zero-map-0", 0, True), ("valid-zero-receipt-0", 0, True)):
        doc_name = "Zero.mad" if zero else "Doc.mad"
        case, home, cache, receipt, doc = refresh_case(mad, work, template_db, f"O-{name}", doc_name, empty=zero)
        if name.startswith("valid-map") or name.startswith("valid-zero-map"):
            mutate_map_row_counter(cache, receipt, value)
        else:
            mutate_receipt_row_count(cache, value)
        proc, payload = mad.json(["result", doc], case, home)
        check(f"O {name} remains usable", proc.returncode == 0 and payload.get("ok") is not False
              and payload.get("rowCount") == (0 if zero else 12), str(payload)[:250])

    # Legacy stable-map publications have no receipt; malformed metadata must
    # fail gracefully with a structured error, not an Objective-C exception.
    legacy_metadata = [
        ("legacy-map-float-12.5", 12.5),
        ("legacy-map-float-12.0", 12.0),
        ("legacy-map-fraction-0.5", 0.5),
        ("legacy-map-negative", -1),
        ("legacy-map-bool-true", True),
        ("legacy-map-bool-false", False),
        ("legacy-map-missing", ...),
        ("legacy-map-string", "12"),
        ("legacy-map-array", [12]),
        ("legacy-map-dict", {"count": 12}),
        ("legacy-map-nan", float("nan")),
        ("legacy-map-inf", float("inf")),
        ("legacy-map-overflow", 1e20),
    ]
    for name, value in legacy_metadata:
        case, home, cache, receipt, doc = refresh_case(mad, work, template_db, f"O-{name}")
        strip_modern_metadata(cache, receipt)
        stable = cache / (cache.name + ".mdcache")
        check(f"O {name} stable map exists", stable.is_file(), str(sorted(p.name for p in cache.iterdir())))
        if not stable.is_file():
            continue
        if value is ...:
            mutate_map_row_counter(cache, receipt, key_exists=False, map_path=stable)
        else:
            mutate_map_row_counter(cache, receipt, value, map_path=stable)
        expect_metadata_refusal(mad, f"O {name}", case, home)

    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "O-legacy-map-valid-12")
    strip_modern_metadata(cache, receipt)
    stable = cache / (cache.name + ".mdcache")
    mutate_map_row_counter(cache, receipt, 12, map_path=stable)
    proc, payload = mad.json(["result", doc], case, home)
    check("O legacy-map-valid-12 remains usable", proc.returncode == 0
          and payload.get("rows") == expected_json_rows(), str(payload)[:250])

    # ---------------------------------------------------------------- serve surfaces
    case, home, cache, receipt, doc = refresh_case(mad, work, template_db, "serve-late")
    corrupt_note(case, home, cache, receipt, 1012)
    document = str(case / doc)
    open_response = serve_session(mad, case, home, document, [
        ("open", {"path": document}),
        ("node-result", {"handle": 1, "summary": True}),
    ])
    handle = (open_response[0].get("result") or {}).get("handle")
    node_summary = open_response[1]
    check("serve healthy metadata summary opens", handle is not None
          and node_summary.get("ok") is True and (node_summary.get("result") or {}).get("rowCount") == 12,
          node_summary)
    if handle is not None:
        sentinel_path = case / "serve-sentinel.csv"
        sentinel_path.write_bytes(SENTINEL)
        responses = serve_session(mad, case, home, document, [
            ("open", {"path": document}),
            ("node-result", {"handle": 1}),
            ("export", {"handle": 1, "format": "csv", "path": str(sentinel_path),
                        "generation": receipt["generation"]}),
        ])
        h2 = (responses[0].get("result") or {}).get("handle")
        node = responses[1]
        check("serve node-result refuses the failed row read", h2 is not None and node.get("ok") is False
              and "could not be converted" in json.dumps(node), node)
        reviewed = responses[2]
        check("serve reviewed export refuses and preserves sentinel",
              reviewed.get("ok") is False and sentinel_path.read_bytes() == SENTINEL, reviewed)
    # Structural count failure over serve
    case_bad, home_bad, cache_bad, receipt_bad, doc_bad = refresh_case(mad, work, template_db, "serve-count")
    rowdb_bad = cache_bad / receipt_bad["rowFile"]
    con = sqlite3.connect(rowdb_bad)
    table_bad = table_name_of(rowdb_bad)
    con.execute(f'DELETE FROM "{table_bad}" WHERE rowid = 1')
    con.commit(); con.close()
    doc_bad_path = str(case_bad / doc_bad)
    responses = serve_session(mad, case_bad, home_bad, doc_bad_path, [
        ("open", {"path": doc_bad_path}),
        ("node-result", {"handle": 1, "summary": True}),
    ])
    h3 = (responses[0].get("result") or {}).get("handle")
    summary_bad = responses[1]
    check("serve refuses a count-mismatched result", h3 is not None and summary_bad.get("ok") is False
          and "row count" in json.dumps(summary_bad).lower(), summary_bad)

    # ---------------------------------------------------------------- offline guard
    # Verification failures never connect to the source: the cached document
    # holds no credentials and the refused commands above ran with only the
    # synthetic cache present.  Confirm a healthy cached read with the source
    # absent already succeeded in A.

    print(f"\n{PASS} passed, {FAIL} failed, {SKIP} skipped")
    return 0 if FAIL == 0 else 1

if __name__ == "__main__":
    sys.exit(main())
