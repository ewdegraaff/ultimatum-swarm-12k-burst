#!/usr/bin/env python3
"""Combine one run that several hosts launched in parallel (each host a shard of the people) into one run folder.

Usage: merge_shards.py OUT_DIR SHARD_DIR [SHARD_DIR ...] [--max-skew-s 0.05]

Each SHARD_DIR is a host's `full/` folder (people.jsonl, A/, B/, C/ with answers.jsonl, timings.jsonl, wave.json),
written with `launch.py --shard I/N`. The hosts must have started each wave at the same epoch (`--start-at`) with
clocks in sync, because the merged timeline puts every capsule on one time axis. For each wave this writes
OUT_DIR/<wave>/{answers.jsonl, timings.jsonl, wave.json, audit-shard<I>.json}:
  t_start / t_end  earliest start and latest end over the shards, wall_s the span between them
  capsules, valid, failed, first_attempt_refused, concurrency   summed over the shards
  shards           per shard: its host's wall time, start offset and capsule count
It refuses to merge if a person is missing or appears twice, or if the shards' wave start times differ by more than
--max-skew-s (a sign the barrier or the clocks were off). Then harness/score.py scores the merged waves against all people.
"""
import json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
OFFERS = 6


def main():
    args = sys.argv[1:]
    skew = 0.05
    if "--max-skew-s" in args:
        i = args.index("--max-skew-s"); skew = float(args[i + 1]); del args[i:i + 2]
    if len(args) < 2:
        sys.exit(__doc__)
    out, shards = args[0], args[1:]
    people = open(os.path.join(shards[0], "people.jsonl")).read()
    for s in shards[1:]:
        if open(os.path.join(s, "people.jsonl")).read() != people:
            sys.exit(f"{s}: a different people.jsonl: the shards were not built from the same people")
    n_people = len(people.splitlines())
    os.makedirs(out, exist_ok=True)
    open(os.path.join(out, "people.jsonl"), "w").write(people)
    for w in "ABC":
        metas = [json.load(open(os.path.join(s, w, "wave.json"))) for s in shards]
        starts = [m["t_start"] for m in metas]   # when each host really started, not the barrier it was given
        if max(starts) - min(starts) > skew:
            sys.exit(f"wave {w}: shard start times differ by {max(starts) - min(starts):.3f} s (limit {skew}): "
                     "the barrier or the clocks are off, so the timelines cannot be put on one axis")
        os.makedirs(os.path.join(out, w), exist_ok=True)
        seen, ans, tim = set(), [], []
        for s in shards:
            for line in open(os.path.join(s, w, "answers.jsonl")):
                r = json.loads(line); key = (r["pid"], r["k"])
                if key in seen:
                    sys.exit(f"wave {w}: {key} appears in more than one shard")
                seen.add(key); ans.append(line.rstrip("\n"))
            tim += [l.rstrip("\n") for l in open(os.path.join(s, w, "timings.jsonl"))]
        if len(seen) != n_people * OFFERS:
            sys.exit(f"wave {w}: {len(seen)} answers for {n_people * OFFERS} capsules: a shard is missing or short")
        open(os.path.join(out, w, "answers.jsonl"), "w").write("\n".join(ans) + "\n")
        open(os.path.join(out, w, "timings.jsonl"), "w").write("\n".join(tim) + "\n")
        t0 = min(m["t_start"] for m in metas); t1 = max(m["t_end"] for m in metas)
        merged = {k: metas[0][k] for k in ("wave", "model", "surface", "retries")}
        merged.update({
            "capsules": sum(m["capsules"] for m in metas), "valid": sum(m["valid"] for m in metas),
            "failed": sum(m["failed"] for m in metas), "first_attempt_refused": sum(m.get("first_attempt_refused", 0) for m in metas),
            "concurrency": sum(m["concurrency"] for m in metas), "wall_s": round(t1 - t0, 3), "t_start": t0, "t_end": t1,
            "hosts": len(shards), "order": metas[0].get("order"),
            "shards": [{"shard": m.get("shard"), "wall_s": m["wall_s"], "start_offset_s": round(m["t_start"] - t0, 3),
                        "capsules": m["capsules"]} for m in metas]})
        json.dump(merged, open(os.path.join(out, w, "wave.json"), "w"), indent=1)
        for i, s in enumerate(shards):
            a = os.path.join(s, w, "audit.json")
            if os.path.exists(a):
                open(os.path.join(out, w, f"audit-shard{i}.json"), "w").write(open(a).read())
        print(f"wave {w}: {merged['valid']}/{merged['capsules']} valid, {len(shards)} hosts, wall {merged['wall_s']} s "
              f"(slowest host {max(m['wall_s'] for m in metas)} s)")
    subprocess.run([sys.executable, "-I", os.path.join(HERE, "..", "harness", "score.py"), os.path.join(out, "people.jsonl"), out], check=True)
    print(f"merged results in {out}")


main()
