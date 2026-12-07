#!/usr/bin/env bash
# Multi-host run from agape. N identical GPU hosts (fleet names s0..s{N-1}, each already prepared with infra/host_prep.sh,
# both models serving), each launching its share of the people (--shard i/N) at its own GPU, one wave at a time with a
# shared start time. Pulls every host's results, merges them, scores them and builds the replay file for the visual.
#
# Env: N (4)  TAG (mh-<time>)  ORDER (person|blocked)  CONC (200, per host)  PEOPLE (2058)  LABEL  RESTART_LLAMA (1: cold prefix cache before the run)
# Use: TAG=mh-rec ORDER=person infra/mh_run.sh
set -uo pipefail
cd "$(dirname "$0")/.."
N="${N:-4}"; TAG="${TAG:-mh-$(date -u +%Y%m%dT%H%MZ)}"; ORDER="${ORDER:-person}"; CONC="${CONC:-200}"; PEOPLE="${PEOPLE:-2058}"
R=runs/$TAG; mkdir -p "$R"; KEY=infra/.keys/${PROJECT_TAG:-ultimatum-swarm}-key.pem
SSHO=(-o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -i "$KEY")
ip() { python3 -I -c "import json;print(json.load(open('infra/fleet/state.json'))['s$1']['ip'])"; }
rsh() { local i=$1; shift; ssh "${SSHO[@]}" "ubuntu@$(ip "$i")" "$@"; }
# a driver that dies stops these pings, so the hosts' reaper ends them after 20 idle minutes
keepalive() { while true; do for i in $(seq 0 $((N - 1))); do rsh $i 'sudo touch /run/swarm-keepalive' 2>/dev/null; done; sleep 60; done; }
cleanup() { kill $KA 2>/dev/null; if [ "${KEEP:-0}" != 1 ]; then python3 -I infra/fleet.py down --all >> "$R/mh.log" 2>&1; fi; }
say() { echo "$(date -u +%FT%TZ) $*" | tee -a "$R/mh.log"; }
keepalive & KA=$!; disown $KA; trap cleanup EXIT   # hosts are terminated when this script ends, success or failure (KEEP=1 to keep them)
say "multi-host run $TAG: $N hosts, order $ORDER, $CONC in flight per host, $PEOPLE people"

# 1. clocks: the merged timeline needs them within a few ms. chrony offset per host, and agape's view of each host's clock.
for i in $(seq 0 $((N - 1))); do
  say "host s$i $(ip $i): $(rsh $i 'chronyc tracking 2>/dev/null | grep -E "System time|Reference ID" | tr "\n" " "')"
done
# 2. cold prefix cache: restart the Llama server on every host
if [ "${RESTART_LLAMA:-1}" = 1 ]; then
  for i in $(seq 0 $((N - 1))); do
    rsh $i 'bash -s' < infra/restart_llama.sh &
  done; wait
  for i in $(seq 0 $((N - 1))); do
    for t in $(seq 1 120); do rsh $i 'curl -sf localhost:8000/v1/models >/dev/null' 2>/dev/null && break; sleep 5; done
  done; say "llama servers restarted"
fi
# 3. the waves, each behind a barrier
for W in A B C; do
  START=$(python3 -c "import time;print(time.time()+45)")
  say "wave $W: barrier at $START"
  for i in $(seq 0 $((N - 1))); do
    ( rsh $i "cd ~/swarm && WAVES=$W SHARD=$i/$N ORDER=$ORDER START_AT=$START PEOPLE=$PEOPLE CONC=$CONC RETRIES=6 SKIP_SCORE=1 \
        RUN=runs/$TAG/full MURMUR_TRACE_RECORDS=on_failure MURMUR_CAPSULE_OMIT=all ENDPOINT_LLAMA=http://127.0.0.1:8000/v1 \
        ENDPOINT_MINITAUR=http://127.0.0.1:8001/v1 MUR=\$HOME/bin/mur bash infra/full_delegated.sh" > "$R/s$i-$W.out" 2>&1
      echo "s$i wave $W rc=$?" >> "$R/mh.log" ) &
  done; wait
  for i in $(seq 0 $((N - 1))); do say "s$i: $(tail -1 "$R/s$i-$W.out")"; done
done
# 4. pull, merge, score, build the replay
for i in $(seq 0 $((N - 1))); do
  mkdir -p "$R/shard-$i"
  rsync -az --exclude wd --exclude capsule -e "ssh ${SSHO[*]}" "ubuntu@$(ip $i)":~/swarm/runs/$TAG/ "$R/shard-$i/" >> "$R/mh.log" 2>&1
  rsync -az -e "ssh ${SSHO[*]}" "ubuntu@$(ip $i)":~/vllm-llama.log "ubuntu@$(ip $i)":~/vllm-minitaur.log "$R/shard-$i/" >> "$R/mh.log" 2>&1
  rsh $i 'chronyc tracking 2>/dev/null | head -6' > "$R/shard-$i/chrony.txt" 2>&1
done
python3 -I scripts/merge_shards.py "$R/merged" $(for i in $(seq 0 $((N - 1))); do echo "$R/shard-$i/full"; done) 2>&1 | tee -a "$R/mh.log"
python3 -I visual/build_data.py "$R/merged" --out "$R/replay.js" \
  --label "${LABEL:-Recorded on $N AWS g6e.8xlarge hosts (1x L40S GPU each, 32 vCPU), mur $(rsh 0 '~/bin/mur version | head -1' | awk '{print $2}'), $CONC in flight per host. Run it yourself at ultimatum-swarm-12k-burst}" | tee -a "$R/mh.log"
say "done: $R/merged (scores), $R/replay.js (visual data)"
