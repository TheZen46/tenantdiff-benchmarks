#!/usr/bin/env python3
"""Summarize tenantdiff JSON v1.0 benchmark outputs into summary.json and summary.md."""

import json
import pathlib
import sys


def main() -> int:
    if len(sys.argv) < 3:
        print("Usage: summarize_result.py <out_dir> <case_name=report.json:expected_exit[:wall_ms]> ...", file=sys.stderr)
        return 2

    out_dir = pathlib.Path(sys.argv[1])
    out_dir.mkdir(parents=True, exist_ok=True)
    rows = []
    all_ok = True

    for spec in sys.argv[2:]:
        parts = spec.split("=")
        name = parts[0]
        meta = parts[1].split(":")
        report_path = pathlib.Path(meta[0])
        expected_exit = int(meta[1])
        wall_ms = int(meta[2]) if len(meta) > 2 else 0

        doc = json.loads(report_path.read_text(encoding="utf-8"))
        res = doc["result"]
        bal = res["balance"]
        exit_code = int(res["exit_code"])
        passed = exit_code == expected_exit
        if not passed:
            all_ok = False

        rows.append({
            "case": name,
            "expected_exit": expected_exit,
            "exit_code": exit_code,
            "verdict": res["verdict"],
            "passed_expectation": passed,
            "total_unique_routes": bal["total_unique_routes"],
            "evaluated": bal["evaluated"],
            "confirmed": bal["confirmed"],
            "suspected": bal["suspected"],
            "pass": bal["pass"],
            "inconclusive": bal["inconclusive"],
            "skipped_empty": bal.get("skipped_empty", 0),
            "skipped_unpaired": bal["skipped_unpaired"],
            "skipped_policy": bal["skipped_policy"],
            "unverified_ratio": round(float(bal["unverified_ratio"]), 4),
            "cli_duration_ms": int(res["duration_ms"]),
            "wall_duration_ms": wall_ms,
        })

    (out_dir / "summary.json").write_text(json.dumps({"ok": all_ok, "cases": rows}, indent=2) + "\n", encoding="utf-8")

    md = [
        "# Tier-1 Benchmark Summary",
        "",
        "| Case | Routes | Expected Exit | Actual Exit | Verdict | Confirmed | Suspected | Pass | Inconclusive | SkipEmpty | Unverified Ratio | CLI (ms) | Status |",
        "| :--- | :---: | :---: | :---: | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
    ]
    for r in rows:
        flag = "PASS" if r["passed_expectation"] else "FAIL"
        md.append(
            f"| {r['case']} | {r['total_unique_routes']} | {r['expected_exit']} | {r['exit_code']} | {r['verdict']} | "
            f"{r['confirmed']} | {r['suspected']} | {r['pass']} | {r['inconclusive']} | {r['skipped_empty']} | "
            f"{r['unverified_ratio']:.2%} | {r['cli_duration_ms']} | {flag} |"
        )
    (out_dir / "summary.md").write_text("\n".join(md) + "\n", encoding="utf-8")
    print("\n".join(md))
    return 0 if all_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
