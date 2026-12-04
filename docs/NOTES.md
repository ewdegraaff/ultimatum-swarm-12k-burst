# Operating notes

Practical notes from running this on AWS. Numbers are from the reference run and will differ on other hardware.

**Launch route.** `infra/full_delegated.sh` starts the launcher in a systemd system unit with `Delegate=yes`, a raised open-file
limit (65,536) and `infra/delegated_launch.sh`, so every `mur run` adopts the unit's cgroup as its delegated parent instead of
asking the user manager for a scope. It saves `mur doctor` output to `doctor.txt`; the line `bursts: suited` confirms the route.
This follows the "launch many capsules at once" guide in the Murmur docs.

**How many at once.** The launcher is set to 200 in flight. On the 64 vCPU machine, wave A (which does not wait much for the model)
ran at 239 to 249 capsules per second for settings from 100 to 600; more in flight did not raise the rate. `infra/remote_runall.sh`
has a `sweep` stage (`STAGES="slice full sweep"`, `SWEEP_CONC="100 200 300 400 600"`) that repeats this on your machine.

**Records.** The harness runs capsules with `trace.records: on_failure` and `trace.timeline: true`, so a successful capsule leaves
no session directory and the launch timeline comes from `~/.murmur/records/timeline.jsonl`. `MURMUR_TRACE_RECORDS=light` keeps mur's
light records instead.

**The `[Capsule]` block.** mur puts a block describing the capsule in front of every system prompt. This harness omits it
(`context.capsule_block.omit`), so the model receives exactly the text in `harness/waves.json`. `FULL_OMIT=none` keeps it. Omitting the
trust notices is only allowed for a capsule with no way to receive a task from someone else, so the manifest then uses
`lifecycle.task_acceptance: none`.

**Quota and capacity.** The instance needs vCPU quota in its family (G and VT for `g6e`), for on-demand or spot. Increases can take
hours, so ask early. Capacity for L40S instances varies a lot by region, zone and
hour; `infra/run.sh` retries across zones and between spot and on-demand. Spot quota and on-demand quota are separate.

**Safety.** Everything the scripts create is tagged `Project=ultimatum-swarm` (`PROJECT_TAG` to change it). The VM shuts down and
terminates itself after `MAX_RUN_HOURS`. `infra/auto_full_run.sh` terminates it when it finishes or fails. If a run is interrupted,
`infra/down.sh` terminates everything with that tag; do not run it while another run you care about is active.

**Models.** Both are served with vLLM on one GPU (0.45 of its memory each, prefix caching on). The answer is constrained to the two
allowed choices and sampled at temperature 1.
