#!/usr/bin/env python3
"""Combine the finished waves of several runs into one run folder and score it.
Usage: merge_waves.py OUT_DIR RUN_DIR [RUN_DIR ...]

Use it after an interrupted run: rerun only the missing waves (WAVES="B C"), then merge the original run folder and the
rerun folders, for example runs/vm-g6e-16xlarge-run/full and runs/vm-g6e-16xlarge-rerun/full.

A wave counts as finished when RUN_DIR/<wave>/answers.jsonl has an answer for every capsule (people x 6 offers). When
several runs have a finished copy of a wave, the one with the most valid answers wins; later runs win ties. All runs must
have the same people.jsonl. The waves are copied (not moved) to OUT_DIR, then harness/score.py writes OUT_DIR/summary.md.
"""
import json, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
OFFERS = 6


def finished(run, wave, n_people):
    f = os.path.join(run, wave, "answers.jsonl")
    if not os.path.exists(f):
        return None
    rows = [json.loads(l) for l in open(f)]
    if len(rows) != n_people * OFFERS:
        return None
    return sum(1 for r in rows if r["valid"])


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    out, runs = sys.argv[1], sys.argv[2:]
    people_files = [os.path.join(r, "people.jsonl") for r in runs]
    for f in people_files:
        if not os.path.exists(f):
            sys.exit(f"{f} is missing: is this a run folder with the waves in it (runs/<tag>/full)?")
    text = open(people_files[0]).read()
    if any(open(f).read() != text for f in people_files[1:]):
        sys.exit("the runs have different people.jsonl: they were not built with the same --n, so they cannot be combined")
    n_people = len(text.splitlines())
    best = {}
    for r in runs:
        for w in sorted(d for d in os.listdir(r) if os.path.isdir(os.path.join(r, d))):
            valid = finished(r, w, n_people)
            if valid is not None and (w not in best or valid >= best[w][0]):
                best[w] = (valid, r)
    if not best:
        sys.exit("no finished wave found in the given runs")
    os.makedirs(out, exist_ok=True)
    shutil.copy(people_files[0], os.path.join(out, "people.jsonl"))
    for w, (valid, r) in sorted(best.items()):
        dst = os.path.join(out, w)
        if os.path.exists(dst):
            shutil.rmtree(dst)
        shutil.copytree(os.path.join(r, w), dst, ignore=shutil.ignore_patterns("wd", "capsule"))
        print(f"wave {w}: {valid} valid answers, from {r}")
    missing = sorted(set("ABC") - set(best))
    if missing:
        print(f"waves not finished anywhere: {' '.join(missing)} (rerun them with WAVES=\"{' '.join(missing)}\")")
    subprocess.run([sys.executable, "-I", os.path.join(HERE, "..", "harness", "score.py"),
                    os.path.join(out, "people.jsonl"), out], check=True)
    print(f"merged results in {out}")


main()
