"""Joins the sync benchmark's results with the server CPU samples taken meanwhile (scripts/bench-sync.sh).

    mise exec -- python test-server/bench_report.py <results.jsonl> <cpu.log> [--books N] [--version TAG]

For each benchmark line that has `startEpoch` and `phases`, prints the line with a `serverCPU`
object added: mean and peak container CPU (100 % = one core) during each sync phase.
"""
from __future__ import annotations

import argparse
import json


def cpu_samples(path: str) -> list[tuple[int, float]]:
    out = []
    with open(path) as f:
        for line in f:
            parts = line.split()
            if len(parts) >= 2 and parts[1].endswith("%"):
                try:
                    out.append((int(parts[0]), float(parts[1].rstrip("%"))))
                except ValueError:
                    pass
    return out


def window(samples, start: float, end: float) -> dict:
    values = [v for t, v in samples if start <= t <= end + 1]
    if not values:
        return {"samples": 0}
    return {"samples": len(values), "meanPct": round(sum(values) / len(values), 1), "peakPct": round(max(values), 1)}


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("results")
    p.add_argument("cpu")
    p.add_argument("--books", type=int)
    p.add_argument("--version")
    a = p.parse_args()
    samples = cpu_samples(a.cpu)
    with open(a.results) as f:
        for line in f:
            if not line.strip():
                continue
            result = json.loads(line)
            if a.books is not None:
                result["serverBooks"] = a.books
            if a.version:
                result["version"] = a.version
            start = result.get("startEpoch")
            if start is not None and isinstance(result.get("phases"), dict):
                result["serverCPU"] = {name: window(samples, start + span["start"], start + span["end"])
                                       for name, span in result["phases"].items()}
            print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    main()
