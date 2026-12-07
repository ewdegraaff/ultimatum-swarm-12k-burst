#!/usr/bin/env python3
"""Launch one wave: one sealed `mur run` per (person, offer), N at a time, with per capsule timing.

Usage:
  launch.py --wave A --people people.jsonl --run-dir runs/x --endpoint http://127.0.0.1:8000/v1 \
            --concurrency 50 [--driver murmur/driver-vllm@0.1.0] [--model-override NAME]
The manifest is rendered once per wave from capsule/murmur.template.yaml and never changes inside a
wave. The person and the offer reach each capsule as its task text (`mur run --task`).
Writes RUN/WAVE/answers.jsonl, timings.jsonl, wave.json.
"""
import argparse, hashlib, json, os, subprocess, sys, threading, time, concurrent.futures as cf

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
OFFERS = [5, 4, 3, 2, 1, 0]  # dollars to the receiver; offer k = QID225+k
# Reference configuration (mur v0.14.0 or later): records kept only for failures, plus the one line timeline per
# session (trace.timeline); murmur's [Capsule] block left out of the system prompt (context.capsule_block.omit).
# MURMUR_TRACE_RECORDS=light and MURMUR_CAPSULE_OMIT=none give mur's defaults instead.
RECORDS = os.environ.get("MURMUR_TRACE_RECORDS", "on_failure")
OMIT = os.environ.get("MURMUR_CAPSULE_OMIT", "all")


def scenario(you):
    # Phrased as Twin-2K-500 phrases it: the QID224 game setup seen from the receiver, then the
    # QID225-230 offer line.
    keep = 5 - you
    return ("Another (anonymous) person was given $5 and has to offer you a way to split the money. "
            "If you accept the offer, you each receive the amount specified in the offer. "
            "If you reject the offer, you both receive nothing. "
            f"The person offers to keep ${keep} for themselves and send you ${you}.")


INTRO = ("In this experiment, you will play the ultimatum game as the receiver. Another person was given $5 and proposes how to "
         "split it between you and them. If you accept the proposal, you each receive the proposed amounts. If you reject it, you "
         "both receive nothing. Each time, indicate your decision by pressing a key: {acc} to accept, {rej} to reject.")


def transcript_text(you, acc, rej):
    """Psych-101 style: instructions with arbitrary key letters, then the trial line ending in `You press <<`."""
    return INTRO.format(acc=acc, rej=rej) + f"\n\nThe other person offers to keep ${5 - you} for themselves and send you ${you}. You press <<"


def keys_for(person):
    """Counterbalanced key order for format transcript: the pair comes from WAVE_C_KEYS, the order from the person's id."""
    k1, k2 = os.environ.get("WAVE_C_KEYS", "D,P").split(",")
    return (k1, k2) if int(person["pid"]) % 2 == 0 else (k2, k1)  # (accept key, reject key)


def job_map(cfg, person):
    if cfg.get("format") == "transcript":
        acc, rej = keys_for(person)
        return {acc: "accept", rej: "reject"}
    return cfg["map"]


def task_text(wave, cfg, person, k):
    you = OFFERS[k]
    if cfg.get("format") == "transcript":
        acc, rej = keys_for(person)
        return transcript_text(you, acc, rej)
    parts = []
    if cfg["persona"]:
        # The profile comes first, so every offer to one person shares the same prefix. "profile" names
        # the people.jsonl field that holds it.
        parts.append("Profile:\n" + person[cfg["profile"]] + "\n")
    parts.append(scenario(you) + f" Would you accept the offer (${5 - you} for the other person, ${you} for you) "
                 "or reject it ($0 for both)?")
    return "\n".join(parts)


def render(cfg, endpoint, model):
    t = open(os.path.join(ROOT, "capsule", "murmur.template.yaml")).read()
    choices = os.environ.get("WAVE_C_KEYS", "D,P").split(",") if cfg.get("format") == "transcript" else cfg["choices"]
    ch = ", ".join(json.dumps(c) for c in choices)
    records = RECORDS
    # trace.timeline keeps one line of timestamps per session under on_failure.
    timeline = "  timeline: true" if records == "on_failure" else ""
    # context.capsule_block.omit: MURMUR_CAPSULE_OMIT=all sends the model only the system prompt from waves.json.
    block, acceptance = "", "single"
    ALL_PARTS = ["name", "version", "work_folder", "network", "limits", "runtime_files",
                 "murmur_md_notice", "untrusted_content_notice"]
    om = OMIT
    # "all", or a comma list of parts ("none" or empty: the standard block).
    omit = ALL_PARTS if om == "all" else [x for x in om.split(",") if x and x != "none"]
    if omit:
        # The trust notices may only go when no caller can hand the capsule a task (E-RUN-067): `none` runs
        # the launch's own task (--task) and exits, which is all these capsules do.
        acceptance = "none"
        block = "  capsule_block:\n    omit: [" + ", ".join(omit) + "]"
    for k, v in {"ENDPOINT": endpoint, "MODEL": model, "SYSTEM_PROMPT": cfg["system_prompt"],
                 "SURFACE": cfg["surface"], "CHOICES": ch, "TIMELINE": timeline, "CAPSULE_BLOCK": block, "TASK_ACCEPTANCE": acceptance,
                 "RECORDS": records}.items():
        t = t.replace("{{" + k + "}}", v)
    return t


def records_dir(workdir):
    return os.path.expanduser("~/.murmur/records") + os.path.abspath(workdir)


def trace_times(sesdir):
    ev = {}
    try:
        for line in open(os.path.join(sesdir, "trace.jsonl")):
            e = json.loads(line)
            ev.setdefault(e["event_type"], e["timestamp"] / 1000.0)
    except Exception:
        pass
    return ev


def run_one(job, a, proj, wavedir, sem):
    with sem:
        wd = os.path.join(wavedir, "wd", job["id"])
        os.makedirs(wd, exist_ok=True)
        out = os.path.join(wd, "answer.txt")
        cmd = [a.mur, "run", "--manifest", os.path.join(proj, "murmur.yaml"), "--task", job["task"],
               "--workdir", wd, "--containment", "sealed", "--no-env-file", "--output", out]
        t0 = time.time()
        attempts = 0
        while True:
            attempts += 1
            p = subprocess.run(cmd, cwd=proj, capture_output=True, text=True, timeout=a.timeout)
            # A launch that mur refused before any session existed is retried. The first-attempt
            # failure stays in the record (attempts > 1), so the defect is not hidden.
            if p.returncode == 0 or "session:" in p.stdout or attempts > a.retries:
                break
            time.sleep(0.2 * attempts)
        t1 = time.time()
    ses = next((l.split()[1] for l in p.stdout.splitlines() if l.startswith("session:")), None)
    rec = {"id": job["id"], "pid": job["pid"], "k": job["k"], "rc": p.returncode, "session": ses,
           "t_launch": t0, "t_exit": t1, "attempts": attempts}
    ans, raw = None, None
    if ses:
        sd = os.path.join(records_dir(wd), ses)
        ev = trace_times(sd)
        rec.update({"t_task_start": ev.get("task_start"), "t_inference_done": ev.get("inference"),
                    "t_session_start": ev.get("session_start")})
        try:  # --output writes the answer only for status ok; the records copy is the fallback
            raw = open(os.path.join(wd, "answer.txt")).read().strip()
        except Exception:
            try:
                raw = open(os.path.join(sd, "out", "result.txt")).read().strip()
            except Exception:
                pass
    if raw is not None:
        tok = "".join(ch for ch in raw if ch.isalpha())  # tolerate a stray period or bracket
        norm = job["map"].get(tok, tok).lower()
        ans = norm if norm in ("accept", "reject") else None
    rec.update({"raw": raw, "answer": ans, "valid": ans is not None and p.returncode == 0})
    if not rec["valid"]:
        rec["stderr_tail"] = (p.stderr or p.stdout)[-400:]
    return rec


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--wave", required=True); ap.add_argument("--people", required=True)
    ap.add_argument("--run-dir", required=True); ap.add_argument("--endpoint", required=True)
    ap.add_argument("--driver", default="murmur/driver-vllm@0.1.0",
                    help="registry reference (default, the published driver) or a path to a .mur.zip")
    ap.add_argument("--mur", default="mur"); ap.add_argument("--concurrency", type=int, default=16)
    ap.add_argument("--model-override"); ap.add_argument("--timeout", type=int, default=600)
    ap.add_argument("--offers", type=int, default=6); ap.add_argument("--retries", type=int, default=3); ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--shard", default="", help="I/N: this host launches the people whose position in the pid order is I mod N (0 based)")
    ap.add_argument("--order", choices=["person", "blocked"], default="person",
                    help="person: the six offers of one person are adjacent (default). blocked: offer 0 for a block of people, then offer 1, "
                         "and so on, so the first request of a person has finished (and its profile is in the model's prefix cache) before the next is sent")
    ap.add_argument("--block", type=int, default=300, help="people per block for --order blocked")
    ap.add_argument("--start-at", type=float, default=0, help="epoch seconds: wait until then before launching (a barrier shared by several hosts)")
    a = ap.parse_args()
    cfg = json.load(open(os.path.join(HERE, "waves.json")))[a.wave]
    cfg.setdefault("map", {})
    model = a.model_override or cfg["model"]
    wavedir = os.path.abspath(os.path.join(a.run_dir, a.wave))
    proj = os.path.join(wavedir, "capsule")
    os.makedirs(proj, exist_ok=True)
    open(os.path.join(proj, "murmur.yaml"), "w").write(render(cfg, a.endpoint, model))
    drv = os.path.abspath(a.driver) if a.driver.endswith(".mur.zip") else a.driver
    for attempt in range(1, 5):  # an install that fails is retried, and its message is shown instead of swallowed
        r = subprocess.run([a.mur, "install", drv], cwd=proj, capture_output=True, text=True)
        if r.returncode == 0:
            break
        print(f"mur install failed (try {attempt}): {(r.stderr or r.stdout).strip()[-400:]}", file=sys.stderr, flush=True)
        if attempt == 4:
            sys.exit(f"mur install failed 4 times: {(r.stderr or r.stdout).strip()[-200:]}")
        time.sleep(3 * attempt)
    people = [json.loads(l) for l in open(a.people)]
    if a.shard:
        si, sn = (int(x) for x in a.shard.split("/"))
        people = [p for i, p in enumerate(people) if i % sn == si]
    mk = lambda p, k: {"id": f"{p['pid']}_{k}", "pid": p["pid"], "k": k, "map": job_map(cfg, p),
                       "task": task_text(a.wave, cfg, p, k)}
    if a.order == "blocked":
        jobs = [mk(p, k) for i in range(0, len(people), a.block) for k in range(a.offers) for p in people[i:i + a.block]]
    else:
        jobs = [mk(p, k) for p in people for k in range(a.offers)]
    if a.limit:
        jobs = jobs[: a.limit]
    # Audit record, kept next to the answers: what exactly was asked. The manifest and the task texts live
    # only in capsule/ and wd/, which are not pulled back from a VM; this file is.
    step = max(1, len(jobs) // 12)
    sample = jobs[:6] + jobs[::step][:12]
    json.dump({"wave": a.wave, "config": cfg, "endpoint": a.endpoint, "model": model, "driver": a.driver,
               "manifest": open(os.path.join(proj, "murmur.yaml")).read(), "capsules": len(jobs),
               "tasks_sha256": hashlib.sha256("\n".join(j["id"] + "\t" + j["task"] for j in jobs).encode()).hexdigest(),
               "task_sample": [{"id": j["id"], "task": j["task"]} for j in sample]},
              open(os.path.join(wavedir, "audit.json"), "w"), indent=1)
    sem = threading.Semaphore(a.concurrency)
    if a.start_at:
        time.sleep(max(0.0, a.start_at - time.time()))
    t_start = time.time()
    with cf.ThreadPoolExecutor(max_workers=max(1, min(len(jobs), a.concurrency))) as ex:
        res = list(ex.map(lambda j: run_one(j, a, proj, wavedir, sem), jobs))
    if RECORDS == "on_failure":
        # Under on_failure a successful capsule leaves no trace file; its timestamps are in the timeline.
        tl = {}
        try:
            for line in open(os.path.expanduser("~/.murmur/records/timeline.jsonl")):
                e = json.loads(line)
                tl[e["session_id"]] = e
        except OSError:
            pass
        for r in res:
            e = tl.get(r.get("session"))
            if e and not r.get("t_task_start"):
                r["t_task_start"] = (e["task_started_ms"] or e["started_ms"]) / 1000.0
                r["t_session_start"] = e["started_ms"] / 1000.0
    t_end = time.time()
    with open(os.path.join(wavedir, "answers.jsonl"), "w") as f:
        for r in res:
            f.write(json.dumps({k: r[k] for k in ("pid", "k", "answer", "raw", "valid")}) + "\n")
    with open(os.path.join(wavedir, "timings.jsonl"), "w") as f:
        for r in res:
            f.write(json.dumps(r) + "\n")
    json.dump({"wave": a.wave, "model": model, "surface": cfg["surface"], "capsules": len(jobs),
               "valid": sum(r["valid"] for r in res), "failed": sum(not r["valid"] for r in res),
               "first_attempt_refused": sum(r["attempts"] > 1 for r in res), "retries": a.retries,
               "concurrency": a.concurrency, "wall_s": round(t_end - t_start, 3), "t_start": t_start,
               "t_end": t_end, "shard": a.shard or None, "order": a.order, "start_at": a.start_at or None,
               "tasks_sha256": hashlib.sha256("\n".join(j["id"] + "\t" + j["task"] for j in jobs).encode()).hexdigest()}, open(os.path.join(wavedir, "wave.json"), "w"), indent=1)
    print(f"wave {a.wave}: {sum(r['valid'] for r in res)}/{len(jobs)} valid in {t_end - t_start:.1f}s")


if __name__ == "__main__":
    main()
