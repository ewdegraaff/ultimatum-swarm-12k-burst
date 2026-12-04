# Reference results

One recorded run, 2026-12-04. AWS `g6e.16xlarge` (1× L40S, 64 vCPU, AMD EPYC 7R13), mur v0.14.0, vLLM 0.31.0, both models on the
one GPU, launched through a delegated parent cgroup (`infra/full_delegated.sh`), 200 capsules in flight, records kept only for
failures plus `trace.timeline`, mur's `[Capsule]` block omitted. 2,058 people × 6 offers per wave. All 37,044 capsules returned a
valid answer; none was refused on its first attempt.

| Wave | Config | Wall time | Capsules per second | Mean in flight | Individual accuracy | Distinct patterns |
|---|---|---|---|---|---|---|
| A | Llama 3.1 8B Instruct, no persona | 51.0 s | 242 | 193 | 70.0% | 16 |
| B | Llama 3.1 8B Instruct, persona | 90.8 s | 136 | 197 | 54.6% | 32 |
| C | Minitaur 8B, no persona | 50.1 s | 246 | 191 | 67.0% | 61 |

Share of offers rejected, by what the receiver gets:

| | $5 | $4 | $3 | $2 | $1 | $0 |
|---|---|---|---|---|---|---|
| People (n = 2,058) | 9% | 7% | 3% | 4% | 30% | 66% |
| Wave A | 9% | 0% | 13% | 45% | 80% | 100% |
| Wave B | 25% | 31% | 45% | 68% | 86% | 100% |
| Wave C | 18% | 19% | 22% | 32% | 43% | 63% |

For scale, two fixed rules that use no model score 85.6% ("accept everything except $0") and 80.3% ("always accept") on the same
people. People show 44 distinct answer patterns of the 64 possible.

Individual accuracy is the share of a person's six answers a wave got right, averaged over everyone. Each answer is one draw at
temperature 1, so a repeat run gives slightly different numbers. `harness/score.py` writes the same tables for your run.
