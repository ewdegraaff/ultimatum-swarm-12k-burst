# Run this experiment with a coding agent

> **Reading this yourself?** Point your coding agent at this file, for example: "Run this experiment by following
> START_HERE.md." The rest of this file is written for the agent.

For a coding agent whose user asked it to run this repository. **Goal:** a finished run in `runs/`, added to the visual,
on a machine the user approved, with nothing left billing. The [README](README.md) describes the experiment.

## Rules

- **Nothing paid without a yes.** Anything that costs money or changes a remote machine waits for the user's explicit yes to
  a specific plan (step 5). A changed machine, provider or time limit needs a new yes. `CONFIRM=1` is that yes in code.
- **The user does what needs their identity:** accounts, logins, tokens, the Llama licence, quota requests. Explain how,
  then check the result.
- **Check, don't ask.** Ask only for the user's decisions: where to run, and the yes. Everything a command can tell you
  (licence, profile, quota, prices, the machine) you find out with `scripts/preflight.sh`.
- **Secrets stay out of sight.** Never print a token, put it on a command line or in a file, or ask for it in the chat.
- **Numbers are live.** Prices, quota and capacity change, and the numbers in this repository describe one past run. Quote
  only what you read today, with its source and time.
- **Report what happened,** including failures and cut-short runs, and confirm that paid machines are gone at the end.

## 1. Find where it can run

Detect, read-only, before asking anything:

```bash
scripts/preflight.sh                          # this machine
aws configure list-profiles; aws sts get-caller-identity
grep -E '^Host ' ~/.ssh/config                # servers the user already uses
```

More than one GPU machine, or AWS quota for more than one VM, also allows a [multi-host](#multi-host) run. Don't ask
whether the user wants one: show it next to the single-host option in step 4.

Offer only what is possible:

| Environment | Needs | Machine lifecycle |
|---|---|---|
| AWS | a profile with GPU quota (G and VT family) | the scripts start and remove the VM |
| Own server, or a VM at GCP, Azure or elsewhere | Linux x86_64 GPU machine reachable with ssh | the user's: the plan says who deletes it and when |
| No GPU | a Linux machine | the launch burst against a stub model: launch rate only, no real answers |

With neither an AWS profile nor a server, say what is missing (a new AWS account starts with 0 GPU quota; approval takes
hours to days) and let the user choose what to set up. Do not ask about budget or time: you propose those in step 4.

**macOS cannot run capsules:** `sealed` containment needs a Linux mount namespace. Say so once and skip step 3's tests; the
real run checks the whole path on the GPU machine first. Never lower containment to `advisory`: those results are not
comparable.

## 2. Get the credentials in place

Ask for everything the chosen environment needs in one message, then run the preflight once.

- **Hugging Face** (any GPU environment): accept the licence at https://huggingface.co/meta-llama/Llama-3.1-8B-Instruct with
  the account that owns the token, and create a **Read** token (fine-grained: read access to public gated repos, nothing
  more). It must reach you as `HF_TOKEN` or `~/.cache/huggingface/token`, in this order of preference:
  1. the harness's own secret setting;
  2. `export HF_TOKEN=...` in `~/.zshrc` or `~/.bashrc`, then restart the agent from a new terminal;
  3. `hf auth login` (or `huggingface-cli login`) if installed, or the user writes the token file themselves.

  Still empty after the user set it? Almost always another shell or a missing restart.
- **AWS:** the user logs in the way they normally do: `aws sso login --profile <name>` for a configured SSO profile,
  `aws configure sso` if none exists yet, `aws configure` for access keys. Set `AWS_PROFILE` like the token above.
  Permissions: `iam/policy.json`.
- **Own server:** `HOST=user@address`, and `SSH_KEY=path` if needed; ssh must work without a password prompt.

Then:

```bash
scripts/preflight.sh aws                      # or: HOST=... SSH_KEY=... scripts/preflight.sh host
                                              # several servers: HOSTS="user@a user@b" scripts/preflight.sh host
```

Work through every `FIX` line with the user until it says `READY`. `mur` must be 0.14.0 or later; the fix is the installer.
If `mur install` hits a GitHub rate limit, use `export GITHUB_TOKEN=$(gh auth token)` for your own commands.

## 3. Free checks (Linux only)

```bash
scripts/fetch_data.sh                         # macOS: only this one
tests/smoke.sh                                # 36 capsules against a stub model
PEOPLE=2058 CONC=200 ./run_waves.sh           # optional: the full launch burst against the stub; the run for "No GPU"
```

## 4. Choose the machine and the limits

What the repository needs as it is:

| | |
|---|---|
| GPU | NVIDIA, about 45 GB: both 8B models served at once |
| CPU | launching is CPU-bound: fewer vCPUs work, more slowly |
| System | Linux x86_64, glibc 2.34+ (Ubuntu 22.04+), NVIDIA driver, systemd, passwordless sudo, python3 with venv |
| Disk | about 100 GB free in the home folder |
| Network | github.com, pypi.org, huggingface.co |

**On AWS,** `scripts/preflight.sh aws` compares the one-L40S `g6e` sizes in every region with quota and prints, read live:
prices, a time and cost range, the worst case at `MAX_RUN_HOURS`, and the **cheapest** and **fastest** option with their
`infra/run.sh` settings. Present both with the exact figures and recommend one. Then:

- **Spot or on-demand:** `infra/run.sh` tries spot first and falls back to on-demand. `SPOT_ONLY=1` never starts on-demand;
  without it, the worst case uses the on-demand price.
- **Time limit:** `MAX_RUN_HOURS` is the VM's lifetime. Set it above the high end of the time range, and rerun the preflight
  with it so the worst case is right.
- **Small machines** (under 16 vCPUs): set `FULL_CONC=50` to leave CPU for the model servers.
- A price the preflight could not read: look it up at AWS and cite it.

**On the user's own machine,** `scripts/preflight.sh host` gives a time range. Time is the constraint there, not cost; if it
is long, offer the cheapest AWS option as well.

**At another provider,** find machines that meet the table, read their prices from the provider, estimate the time with the
model in `scripts/preflight.sh`, and present the cheapest and the fastest the same way.

**Single host and multi-host:** where the preflight shows a multi-host line, present both side by side: the machines, the
time for the whole run and for the waves alone, and on a provider the cost and the worst case. Multi-host shortens the
waves about as many times as there are hosts; setup takes the same time, and the cost is usually several times higher.

Guidance from the reference run:

- AWS GPU quota starts at 0 vCPUs, separately for spot and on-demand; 4 vCPUs (`g6e.xlarge`) is the smallest useful
  request. Requests were granted within hours, or not at all.
- L40S capacity was at times unavailable for hours. More `REGIONS`, or more sizes in `CHOICES`, help.
- A 24 GB GPU (L4, A10G) holds one model at a time: serve Llama for waves A and B, then Minitaur for wave C. That needs changes
  to `infra/bootstrap.sh` and `infra/remote_runall.sh`; propose them before making them. A 16 GB GPU (T4) does not fit.

## 5. Ask for approval

A short plan, then wait for an explicit yes:

- where: the provider, machine and region, and the cheapest and fastest options with your recommendation;
- the price per hour (with source and time), and the on-demand fallback unless `SPOT_ONLY=1`;
- the time limit, the expected time and cost, and the worst case (highest price × time limit);
- what gets created and how it goes away. On AWS: one VM, a key pair and a security group (ssh from the user's IP), all
  tagged `Project=ultimatum-swarm` and removed at the end. On their own machine: mur in `~/bin`, vLLM in `~/venv`, models
  in `~/.cache/huggingface`, and a systemd drop-in whose setup restarts the user's systemd manager, stopping their user
  services; a dedicated machine or user is best;
- what happens if the run is interrupted (step 7).

## 6. Run

```bash
CONFIRM=1 CHOICES=... REGIONS=... MAX_RUN_HOURS=... infra/run.sh --background      # AWS, settings from the preflight
HOST=... SSH_KEY=... CONFIRM=1 infra/run_on_host.sh --background                    # own machine
tail -f infra/auto.log
```

Both run the preflight first and stop if it fails; `--background` keeps the run going if your session ends. Report the
milestones from `infra/auto.log`: machine up, models up, each stage, results pulled. The VM installs the model driver from
GitHub; if a stage log shows a rate limit, tell the user rather than copying their GitHub token to the VM.

### Multi-host

Each host runs its own models and a share of the people (`SHARD`), and all start each wave at the same moment
(`START_AT`). `infra/run.sh` and `infra/run_on_host.sh` run one host only, so you drive these steps yourself.

- **AWS, spot or on-demand:** use at most one spot VM and on-demand for the rest. Hosts already up are billed while you
  wait for more spot capacity, which can cost more than spot saves.
- **Start AWS VMs** (after the yes), one at a time, each with its own tag:
  `PROJECT_TAG=ultimatum-swarm-<i> REGION=... ITYPE=... MAX_HOURS=... MARKET=ondemand infra/up.sh` (leave `MARKET` out
  for the spot one). Note each IP from `infra/state.json` before the next; the key is
  `infra/.keys/ultimatum-swarm-<i>-key.pem`. Don't start hosts you are not ready to use at once.
- **Prepare** all hosts in parallel: `HOST=... SSH_KEY=... infra/bootstrap.sh all`, then wait until ports 8000 and 8001
  answer on every host. Check that the clocks are synchronised (`timedatectl` or `chronyc tracking`).
- **Run** one wave at a time. Pick `START=$(( $(date +%s) + 45 ))` and run on every host `i` of `N` (from 0) at once:
  `ssh ... "cd ~/swarm && RUN=runs/<tag>/full WAVES=A SHARD=$i/$N START_AT=$START SKIP_SCORE=1 bash infra/full_delegated.sh"`.
  Then B and C, each with a new `START`.
- **Collect:** copy each host's `~/swarm/runs/<tag>/full/` to `runs/<tag>/shard-<i>/`, then
  `python3 scripts/merge_shards.py runs/<tag>/full runs/<tag>/shard-*`. It refuses missing people and late starts.
- **Remove** AWS VMs as soon as the results are copied, or when anything fails:
  `PROJECT_TAG=ultimatum-swarm-<i> infra/down.sh`. Check the login is still valid first, and confirm with
  `aws ec2 describe-instances` that none is left: `MAX_HOURS` is only the last resort.
- **Report** it as a multi-host run, with the number of hosts, also in the visual's label.

## 7. If a run is interrupted

The unit of work is a wave. Each finished wave is copied back within a minute, so finished waves survive a reclaimed spot
VM. Never restart from wave A because a later wave was cut short.

1. The end of `infra/auto.log` lists the waves finished and not finished, and says when the machine stopped answering
   (`run_on_host.sh` exit code 4). A finished wave has `runs/<tag>/full/<wave>/wave.json`.
2. Tell the user, with the cost of rerunning only the missing waves (a new machine needs a new yes).
3. Rerun them into a new folder: `WAVES="B C" RUN_SUFFIX=rerun` (and `STAGES=full` to skip the slice check). On AWS the
   folder is `runs/vm-<type>-<RUN_SUFFIX>`; on the user's own machine, set `TAG`.
4. Merge and score: `python3 scripts/merge_waves.py runs/merged <first run>/full <rerun>/full`. It takes the best finished
   copy of each wave and names any wave still missing. Say in the visual's label that the waves come from more than one run.

## 8. Afterwards

- **AWS:** `infra/auto.log` ends with `teardown finished`, and in every region used this lists nothing:
  `aws ec2 describe-instances --filters 'Name=tag:Project,Values=ultimatum-swarm*' Name=instance-state-name,Values=pending,running`.
  If something is left, ask before `infra/down.sh`: it removes everything with that tag, another run's too.
- **Own machine:** the model servers are stopped; tell the user what was installed (step 5).
- **Visual:** add the run next to the two proof runs that ship with the repository:
  `python3 visual/build_data.py runs/<tag>/full --label "Recorded on <machine>, mur <version>"`.
- **Summary for the user:** the machine, the time, the cost, and the numbers from `runs/<tag>/full/summary.md`.
