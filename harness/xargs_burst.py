#!/usr/bin/env python3
"""Launch one wave's capsules with `xargs -P` instead of harness/launch.py's Python thread pool.

Same manifest, same task texts, same `mur run` command line as launch.py; only the process that
holds the concurrency differs. Used to tell launcher cost from host and mur cost.

Usage: xargs_burst.py --wave A --people people.jsonl --run-dir DIR --endpoint URL --concurrency 200 [--mur mur]
Writes DIR/<wave>/xargs.json with wall time and counts. Answers are the files DIR/<wave>/wd/<id>/answer.txt.
Run it inside the delegated unit (infra/full_delegated.sh style) exactly like launch.py.
"""
import argparse, json, os, shlex, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import launch  # noqa: E402  (render, task_text: the same code the real launcher uses)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--wave", required=True); ap.add_argument("--people", required=True)
    ap.add_argument("--run-dir", required=True); ap.add_argument("--endpoint", required=True)
    ap.add_argument("--concurrency", type=int, default=200); ap.add_argument("--mur", default="mur")
    ap.add_argument("--driver", default="murmur/driver-vllm@0.1.0"); ap.add_argument("--offers", type=int, default=6)
    a = ap.parse_args()
    cfg = json.load(open(os.path.join(HERE, "waves.json")))[a.wave]; cfg.setdefault("map", {})
    wavedir = os.path.abspath(os.path.join(a.run_dir, a.wave)); proj = os.path.join(wavedir, "capsule")
    os.makedirs(proj, exist_ok=True)
    open(os.path.join(proj, "murmur.yaml"), "w").write(launch.render(cfg, a.endpoint, cfg["model"]))
    r = subprocess.run([a.mur, "install", a.driver], cwd=proj, capture_output=True, text=True)
    if r.returncode:
        sys.exit(f"mur install failed: {(r.stderr or r.stdout).strip()[-300:]}")
    people = [json.loads(l) for l in open(a.people)]
    jobs = [(f"{p['pid']}_{k}", launch.task_text(a.wave, cfg, p, k)) for p in people for k in range(a.offers)]
    jf = os.path.join(wavedir, "xargs.jobs")
    with open(jf, "wb") as f:  # id NUL task NUL ...
        for jid, task in jobs:
            f.write(jid.encode() + b"\0" + task.encode() + b"\0")
    one = os.path.join(wavedir, "one.sh")
    with open(one, "w") as f:
        f.write("#!/bin/bash\n"
                f"wd={shlex.quote(wavedir)}/wd/$1; mkdir -p \"$wd\"\n"
                f"cd {shlex.quote(proj)} && exec {shlex.quote(a.mur)} run --manifest {shlex.quote(proj)}/murmur.yaml "
                "--task \"$2\" --workdir \"$wd\" --containment sealed --no-env-file --output \"$wd/answer.txt\" "
                ">/dev/null 2>\"$wd/err.txt\"\n")
    os.chmod(one, 0o755)
    t0 = time.time()
    subprocess.run(["xargs", "-0", "-n", "2", "-P", str(a.concurrency), one], stdin=open(jf, "rb"), check=False)
    t1 = time.time()
    ok = sum(1 for jid, _ in jobs if os.path.exists(os.path.join(wavedir, "wd", jid, "answer.txt")))
    json.dump({"wave": a.wave, "capsules": len(jobs), "answered": ok, "concurrency": a.concurrency,
               "wall_s": round(t1 - t0, 3), "per_s": round(len(jobs) / (t1 - t0), 1), "t_start": t0, "t_end": t1},
              open(os.path.join(wavedir, "xargs.json"), "w"), indent=1)
    print(f"wave {a.wave}: {ok}/{len(jobs)} answered in {t1 - t0:.1f}s ({len(jobs) / (t1 - t0):.0f}/s) with xargs -P {a.concurrency}")


if __name__ == "__main__":
    main()
