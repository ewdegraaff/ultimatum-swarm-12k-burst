#!/usr/bin/env python3
"""Score waves against the real people.  Usage: score.py PEOPLE_JSONL RUN_DIR [WAVE ...]

Per wave: valid answers, rejection rate per offer level next to the human rate, individual
accuracy (share of valid answers equal to the same person's real answer), and the number of
distinct 6 answer patterns across the people. Writes RUN_DIR/summary.json and summary.md.

Accuracy has two parts. accuracy_if_blind is what a wave would score if, at each offer, it rejected
at its own rate but chose WHO to reject at random; person_gain = accuracy - accuracy_if_blind is the
part that comes from knowing the person. The two fixed rules give the scale.
"""
import json, os, sys, collections

OFFERS = [5, 4, 3, 2, 1, 0]


def main():
    people = {p["pid"]: p for p in map(json.loads, open(sys.argv[1]))}
    run = sys.argv[2]
    waves = sys.argv[3:] or sorted(d for d in os.listdir(run) if os.path.exists(f"{run}/{d}/answers.jsonl"))
    human = [sum(p["truth"][k] == "reject" for p in people.values()) / len(people) for k in range(6)]
    out = {"people": len(people), "human_reject_rate": human, "waves": {}}
    hpat = {tuple(p["truth"]) for p in people.values()}
    out["human_distinct_patterns"] = len(hpat)
    rules = {"always accept": ["accept"] * 6, "accept all but $0": ["accept"] * 5 + ["reject"]}
    out["rules_accuracy"] = {name: sum(r[k] == p["truth"][k] for p in people.values() for k in range(6))
                             / (6 * len(people)) for name, r in rules.items()}
    for w in waves:
        rows = [json.loads(l) for l in open(f"{run}/{w}/answers.jsonl")]
        ok = [r for r in rows if r["valid"]]
        rej = []
        for k in range(6):
            rk = [r for r in ok if r["k"] == k]
            rej.append(sum(r["answer"] == "reject" for r in rk) / len(rk) if rk else None)
        match = sum(r["answer"] == people[r["pid"]]["truth"][r["k"]] for r in ok)
        pats = collections.defaultdict(dict)
        for r in ok:
            pats[r["pid"]][r["k"]] = r["answer"]
        full = {tuple(v[k] for k in range(6)) for v in pats.values() if len(v) == 6}
        blind = None
        if ok and all(x is not None for x in rej):
            n_k = [sum(r["k"] == k for r in ok) for k in range(6)]
            blind = sum(n_k[k] * (rej[k] * human[k] + (1 - rej[k]) * (1 - human[k])) for k in range(6)) / len(ok)
        acc = match / len(ok) if ok else None
        out["waves"][w] = {"capsules": len(rows), "valid": len(ok), "invalid": len(rows) - len(ok),
                           "reject_rate": rej, "accuracy": acc, "accuracy_if_blind": blind,
                           "person_gain": None if blind is None else acc - blind,
                           "distinct_patterns": len(full)}
    json.dump(out, open(f"{run}/summary.json", "w"), indent=1)
    f = lambda x: "n/a" if x is None else f"{x:.2f}"
    lines = [f"People: {len(people)}. Human distinct patterns: {len(hpat)}.", "",
             "| Receiver gets | " + " | ".join(f"${o}" for o in OFFERS) +
             " | Accuracy | If blind | Person gain | Valid | Patterns |",
             "|---|" + "---|" * 11, "| Human reject | " + " | ".join(f(x) for x in human) + " | | | | | |"]
    for w, d in out["waves"].items():
        g = "n/a" if d["person_gain"] is None else f"{d['person_gain']:+.3f}"
        lines.append(f"| Wave {w} reject | " + " | ".join(f(x) for x in d["reject_rate"]) +
                     f" | {f(d['accuracy'])} | {f(d['accuracy_if_blind'])} | {g} | {d['valid']}/{d['capsules']}"
                     f" | {d['distinct_patterns']} |")
    lines += ["", "Rules: " + ", ".join(f"{k} {v:.3f}" for k, v in out["rules_accuracy"].items())]
    open(f"{run}/summary.md", "w").write("\n".join(lines) + "\n")
    print("\n".join(lines))


if __name__ == "__main__":
    main()
