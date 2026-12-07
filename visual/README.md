# visual

A static page that replays a recorded run: capsules launched, up, answered, and the reject rate per offer, with the real
people as the dashed line. No server needed; open `index.html` in a browser.

The run picker at the top right chooses what to replay:

| Run | Data file | Committed |
|---|---|---|
| Single-host proof run (default) | `data/proof.js`, recorded on one machine | yes |
| Multi-host proof run | `data/multihost.js`, recorded on four machines, each running a quarter of the people with its own GPU | yes |
| Your runs, named by start time | `data/run-<UTC start time>.js`, listed in `data/local-runs.js` | no (`.gitignore`) |

To add your own run:

```bash
python3 visual/build_data.py runs/<run>/full --label "Recorded on <machine>, mur <version>"
```

`<run>/full` is the folder `run_waves.sh` writes (waves `A`, `B`, `C`, with `timings.jsonl` and `wave.json` each, plus
`summary.json`). The page shows the label in its footer, and links the repository name, `ultimatum-swarm-12k-burst`, if the
label contains it. `index.html?run=<UTC start time>` opens a run directly.

Keys: `1` `2` `3` play a wave, space plays all three or pauses, `s` shows the summary. Clicking **Play all three** while the
waves play shows all three finished.
