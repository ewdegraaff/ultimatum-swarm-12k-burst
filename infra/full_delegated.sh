#!/usr/bin/env bash
# Runs ON the VM. Launches the waves as the Murmur guide "launch many capsules at once" recommends: the launcher runs in a system
# unit with Delegate=yes (as this user, with 65,536 open files) through delegated_launch.sh, so every `mur run` adopts the
# unit's cgroup as its delegated parent and asks systemd for nothing. `mur doctor` is run first through the same unit and
# its answer saved, to show that launches adopt it (look for "bursts: suited").
# Env: RUN (required)  PEOPLE (2058)  CONC (200)  RETRIES (6)  WAVES ("A B C")  MURMUR_TRACE_RECORDS  MURMUR_CAPSULE_OMIT
#      WAVE_C_KEYS (D,P)  ENDPOINT_LLAMA  ENDPOINT_MINITAUR  MUR
#      SHARD (I/N)  ORDER (person|blocked)  START_AT (epoch)  SKIP_SCORE  LAUNCH (command run in the unit, default ./run_waves.sh)
set -uo pipefail
cd ~/swarm
: "${RUN:?RUN is required}"; mkdir -p "$RUN"
MUR="${MUR:-$HOME/bin/mur}"
UNIT=(sudo systemd-run --quiet --wait --collect --pipe --uid="$(id -u)" --gid="$(id -g)" -p Delegate=yes
      -p LimitNOFILE=65536 --working-directory="$PWD" --setenv=HOME="$HOME"
      --setenv=PATH="$HOME/bin:/usr/local/bin:/usr/bin:/bin")
"${UNIT[@]}" bash "$HOME/swarm/infra/delegated_launch.sh" "$MUR" doctor > "$RUN/doctor.txt" 2>&1
grep -E "cgroup scope:|host setup:|delegated parent:|bursts:|open files:" "$RUN/doctor.txt" | sed 's/^/doctor: /'
# Host CPU, memory, disk and run queue once a second for the whole run.
vmstat -w -t 1 > "$RUN/vmstat-$(echo "${WAVES:-A B C}" | tr -d " ").log" 2>&1 &
VM=$!
{ grep -E '^model name' /proc/cpuinfo | sort | uniq -c; nproc; } > "$RUN/host-cpu.txt" 2>&1
trap 'kill $VM 2>/dev/null' EXIT
"${UNIT[@]}" \
  --setenv=PEOPLE="${PEOPLE:-2058}" --setenv=CONC="${CONC:-200}" --setenv=RETRIES="${RETRIES:-6}" \
  --setenv=RUN="$RUN" --setenv=MUR="$MUR" --setenv=WAVES="${WAVES:-A B C}" \
  --setenv=WAVE_C_KEYS="${WAVE_C_KEYS:-D,P}" \
  --setenv=SHARD="${SHARD:-}" --setenv=ORDER="${ORDER:-}" --setenv=START_AT="${START_AT:-}" --setenv=SKIP_SCORE="${SKIP_SCORE:-}" \
  --setenv=MURMUR_TRACE_RECORDS="${MURMUR_TRACE_RECORDS:-on_failure}" --setenv=MURMUR_CAPSULE_OMIT="${MURMUR_CAPSULE_OMIT:-all}" \
  --setenv=ENDPOINT_LLAMA="${ENDPOINT_LLAMA:-http://127.0.0.1:8000/v1}" \
  --setenv=ENDPOINT_MINITAUR="${ENDPOINT_MINITAUR:-http://127.0.0.1:8001/v1}" \
  bash "$HOME/swarm/infra/delegated_launch.sh" ${LAUNCH:-./run_waves.sh}
