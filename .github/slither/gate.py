"""Fail when slither reports more High-impact findings than the reviewed baseline allows.

Usage: python3 gate.py <slither.json> <baseline.json> [--write]

Findings are counted per fingerprint: detector | contract | function (no line numbers, so moving
code doesn't make an old finding look new). The check fails when any fingerprint's count rises above
its baseline, so a second finding in an already-baselined function still fails. Medium and Low
findings are listed in the job summary and never fail.

--write rewrites the baseline from the current findings. Only do that once a reviewer has looked at
every new entry, and say so in the PR. The baseline should only shrink.
"""

import collections
import json
import os
import sys


def fingerprint(result):
    elements = result.get("elements", [])
    first = elements[0] if elements else {}
    parent = first.get("type_specific_fields", {}).get("parent", {}).get("name", "")
    return f"{result['check']} | {parent} | {first.get('name', '')}"


def summary(lines):
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a") as f:
            f.write("\n".join(lines) + "\n")


def main():
    report, baseline_path = sys.argv[1], sys.argv[2]
    data = json.load(open(report))
    if not data.get("success"):
        print(f"::error::slither failed: {data.get('error')}")
        return 1
    results = data["results"].get("detectors", [])
    highs = [r for r in results if r["impact"] == "High"]
    counts = collections.Counter(fingerprint(r) for r in highs)

    if "--write" in sys.argv:
        with open(baseline_path, "w") as f:
            json.dump(dict(sorted(counts.items())), f, indent=2)
            f.write("\n")
        print(f"wrote {len(highs)} High findings ({len(counts)} fingerprints) to {baseline_path}")
        return 0

    baseline = json.load(open(baseline_path))
    over = {k: n for k, n in counts.items() if n > baseline.get(k, 0)}
    stale = {k: n for k, n in baseline.items() if counts.get(k, 0) < n}

    lines = [f"### slither: {len(highs)} High ({sum(baseline.values())} baselined)"]
    for k in sorted(over):
        print(f"::error::New High slither finding: {k} ({counts[k]} now, {baseline.get(k, 0)} baselined)")
        for r in highs:
            if fingerprint(r) == k:
                print(r["description"].strip())
        lines.append(f"- **new** `{k}`: {counts[k]} (baseline {baseline.get(k, 0)})")
    for k in sorted(stale):
        print(f"::warning::Fewer findings than baselined; lower it in {baseline_path}: {k} "
              f"({counts.get(k, 0)} now, {stale[k]} baselined)")
    others = collections.Counter((r["impact"], r["check"]) for r in results if r["impact"] != "High")
    if others:
        lines.append("\nMedium and Low (not gated):")
        lines += [f"- {impact} `{check}`: {n}" for (impact, check), n in sorted(others.items())]
    summary(lines)
    return 1 if over else 0


if __name__ == "__main__":
    sys.exit(main())
