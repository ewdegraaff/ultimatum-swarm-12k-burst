#!/usr/bin/env python3
"""Pack one full run into a data file for the stage visual.

    build_data.py RUN_DIR [--label TEXT] [--out FILE]

RUN_DIR is a run's `full/` folder (A/, B/, C/ with timings.jsonl and wave.json, plus summary.json).
Writes `window.RUN = {...}`: per wave the recorded capsule timeline as integer milliseconds from the
wave start, [launched, up (task started), answered (exit), offer index, rejected], and the scores.
A plain script file, so the page works from file:// without a server.

By default the file is visual/data/run-<UTC start time>.js, and visual/data/local-runs.js is rewritten to list
every such file, so the page's run picker offers it. Neither is committed; the proof runs (visual/data/proof.js, multihost.js)
is never touched unless you name it with --out.
"""
import glob, json, os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))


def write_manifest():
    ids = sorted(os.path.basename(p)[4:-3] for p in glob.glob(os.path.join(HERE, "data", "run-*.js")))
    with open(os.path.join(HERE, "data", "local-runs.js"), "w") as f:
        f.write("window.LOCAL_RUNS = " + json.dumps(ids) + ";\n")
    return ids


def main():
    if len(sys.argv) < 2 or sys.argv[1].startswith("-"):
        raise SystemExit(__doc__)
    run_dir = sys.argv[1]
    label = sys.argv[sys.argv.index("--label") + 1] if "--label" in sys.argv else ""
    out = sys.argv[sys.argv.index("--out") + 1] if "--out" in sys.argv else None
    summary = json.load(open(os.path.join(run_dir, "summary.json")))
    waves = {}
    for w in ("A", "B", "C"):
        meta = json.load(open(os.path.join(run_dir, w, "wave.json")))
        t0 = meta["t_start"]
        rows = []
        for line in open(os.path.join(run_dir, w, "timings.jsonl")):
            r = json.loads(line)
            if not r.get("valid"):
                rows.append([round((r["t_launch"] - t0) * 1000), -1, round((r["t_exit"] - t0) * 1000), r["k"], -1])
                continue
            up = r.get("t_task_start") or r["t_exit"]
            rows.append([round((r["t_launch"] - t0) * 1000), round((up - t0) * 1000),
                         round((r["t_exit"] - t0) * 1000), r["k"], 1 if r["answer"] == "reject" else 0])
        rows.sort(key=lambda x: x[0])
        s = summary["waves"][w]
        ups = [x[1] for x in rows if x[1] >= 0]
        # Capsules alive at once, from the recorded times: in flight = launched to answered; answering =
        # task started to answered. Mean over the wave's wall time, peak from a sweep over the events.
        def alive(pairs):
            ev = sorted([(a, 1) for a, b in pairs] + [(b, -1) for a, b in pairs], key=lambda e: (e[0], e[1]))
            cur = peak = 0
            for _, d in ev:
                cur += d; peak = max(peak, cur)
            return peak
        wall_ms = meta["wall_s"] * 1000
        fl = [(x[0], x[2]) for x in rows]
        ans = [(x[1], x[2]) for x in rows if x[1] >= 0]
        mean_in_flight = sum(b - a for a, b in fl) / wall_ms
        mean_answering = sum(b - a for a, b in ans) / wall_ms
        waves[w] = {
            "model": meta["model"], "surface": meta.get("surface"), "capsules": meta["capsules"],
            "valid": meta["valid"], "failed": meta["failed"], "first_attempt_refused": meta.get("first_attempt_refused", 0),
            "concurrency": meta.get("concurrency"), "wall_s": meta["wall_s"],
            "all_up_s": round(max(ups) / 1000, 1) if ups else None,
            "reject_rate": s["reject_rate"], "accuracy": s["accuracy"], "distinct_patterns": s["distinct_patterns"],
            "person_gain": s.get("person_gain"), "accuracy_if_blind": s.get("accuracy_if_blind"),
            "mean_in_flight": round(mean_in_flight, 1), "peak_in_flight": alive(fl),
            "mean_answering": round(mean_answering, 1), "peak_answering": alive(ans),
            "rows": rows,
        }
    started = min(json.load(open(os.path.join(run_dir, w, "wave.json")))["t_start"] for w in ("A", "B", "C"))
    if out is None:
        out = os.path.join(HERE, "data", "run-" + time.strftime("%Y%m%dT%H%M%SZ", time.gmtime(started)) + ".js")
    data = {
        "label": label, "people": summary["people"], "offers_receiver_gets": [5, 4, 3, 2, 1, 0],
        "human_reject_rate": summary["human_reject_rate"], "human_distinct_patterns": summary.get("human_distinct_patterns"),
        "waves": waves,
    }
    with open(out, "w") as f:
        f.write("window.RUN = ")
        json.dump(data, f, separators=(",", ":"))
        f.write(";\n")
    print(f"wrote {out}: {sum(len(w['rows']) for w in waves.values())} capsules, {os.path.getsize(out) // 1024} KB")
    if os.path.basename(out).startswith("run-"):
        write_manifest()
        print("open visual/index.html and pick the run at the top right")

if __name__ == "__main__":
    main()
