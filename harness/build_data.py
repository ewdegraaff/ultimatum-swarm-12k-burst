#!/usr/bin/env python3
"""Build people.jsonl from Twin-2K-500: the wave B profile + the six real receiver answers per person.

Usage: build_data.py DATA_DIR OUT_JSONL [--n N]
Deterministic: people are sorted by pid, the first N are kept.
"""
import csv, json, re, sys, argparse

# Receiver items, in offer order. Offer k gives the receiver 5-k dollars.
ULT = [f"QID{i}" for i in range(225, 231)]
# Never shown to any twin. Sender, dictator style split, trust game, free text about the games.
LEAK = {"QID224", "QID231", "QID117", "QID118", "QID119", "QID120", "QID121", "QID122",
        "QID271", "QID272", "QID275"} | set(ULT)
# Self-concept free text, forced response: aspire to be, ought to be, actually are.
OWN = [("QID268_TEXT", "The person you aspire to be"),
       ("QID269_TEXT", "The person you feel you ought to be"),
       ("QID270_TEXT", "The person you actually are")]
# Any of these in someone's own words stops the build: a trace of the money games.
LEAK_WORDS = re.compile(r"ultimatum|trust ?game|dictator|accept(ed)? (the |your )?offer|offers? to keep"
                        r"|\$5 and|split the money|receiver", re.I)
# Hits read by hand and found harmless. Any other hit still stops the build.
LEAK_REVIEWED = {("841", "QID268_TEXT")}  # reviewed by hand: not about the game
assert not LEAK & {q.split("_")[0] for q, _ in OWN}, "a profile field is on the never-shown list"
# BFI-44, standard keying, 1 based item numbers; R means reverse scored.
BFI = {
    "Extraversion": [1, -6, 11, 16, -21, 26, -31, 36],
    "Agreeableness": [-2, 7, -12, 17, 22, -27, 32, -37, 42],
    "Conscientiousness": [3, -8, 13, -18, -23, 28, 33, 38, -43],
    "Neuroticism": [4, -9, 14, 19, -24, 29, -34, 39],
    "Openness": [5, 10, 15, 20, 25, 30, -35, 40, -41, 44],
}
SCALE = {"Disagree strongly": 1, "Disagree a little": 2, "Neither agree nor disagree": 3,
         "Agree a little": 4, "Agree strongly": 5}


def bfi_scores(row):
    out = {}
    for trait, items in BFI.items():
        vals = []
        for it in items:
            v = SCALE.get(row.get(f"QID25_{abs(it)}", ""))
            if v is None:
                continue
            vals.append(6 - v if it < 0 else v)
        out[trait] = sum(vals) / len(vals) if vals else None
    return out


def level(x):
    return "low" if x < 2.5 else "high" if x > 3.5 else "average"


def big5_line(lab):
    sc = bfi_scores(lab)
    return "Your personality (Big Five, 1 to 5): " + ", ".join(
        f"{t} {v:.1f} ({level(v)})" for t, v in sc.items() if v is not None)


def memory(lab):
    """The person's own words about themselves, plus the Big Five line. Nothing else."""
    lines = ["This is what you once wrote about yourself.", ""]
    for q, label in OWN:
        text = " ".join(lab[q].split())  # one line, whitespace normalised
        if not text:  # forced response in the survey: never seen, but never silently blank
            raise SystemExit(f"pid {lab['pid']}: empty {q}")
        if LEAK_WORDS.search(text) and (lab["pid"], q) not in LEAK_REVIEWED:
            raise SystemExit(f"pid {lab['pid']}: leak check failed in {q}")
        lines.append(f'{label}: "{text}"')
    lines += ["", big5_line(lab)]
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("data"); ap.add_argument("out"); ap.add_argument("--n", type=int, default=2)
    a = ap.parse_args()
    num = {r["pid"]: r for r in csv.DictReader(open(f"{a.data}/wave1_3_response.csv", encoding="utf-8"))}
    lab = {r["pid"]: r for r in csv.DictReader(open(f"{a.data}/wave1_3_response_label.csv", encoding="utf-8"))}
    pids = sorted(num, key=lambda p: int(p) if p.isdigit() else p)[: a.n]
    with open(a.out, "w") as f:
        for pid in pids:
            truth = []
            for q in ULT:
                v = num[pid][q]
                assert v in ("1", "2"), (pid, q, v)
                truth.append("accept" if v == "1" else "reject")
            f.write(json.dumps({"pid": pid, "memory": memory(lab[pid]), "truth": truth}) + "\n")
    print(f"wrote {len(pids)} people to {a.out}")


if __name__ == "__main__":
    main()
