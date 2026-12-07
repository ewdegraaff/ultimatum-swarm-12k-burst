#!/usr/bin/env bash
# Phase 0 from agape: bring up ONE g6e.8xlarge (spot for up to an hour, then on-demand), prepare it, run the plumbing check,
# then infra/phase0.sh there, and pull the results to runs/phase0/. The VM is left running (it becomes shard 0 of the
# multi-host run); terminate it with `python3 infra/fleet.py down p0`.   Needs: AWS login, HF token, the budget watchdog.
set -uo pipefail
cd "$(dirname "$0")/.."
NAME="${NAME:-s0}"; TYPE="${TYPE:-g6e.8xlarge}"; OUT=runs/phase0; mkdir -p "$OUT"
KEY=infra/.keys/${PROJECT_TAG:-ultimatum-swarm}-key.pem
python3 -I infra/fleet.py up "$NAME" "$TYPE" --max-hours "${MAX_HOURS:-4}" | tee "$OUT/up.log"
IP=$(python3 -I -c "import json;print(json.load(open('infra/fleet/state.json'))['$NAME']['ip'])")
HOST=ubuntu@$IP SSH_KEY=$KEY LOGDIR=$OUT infra/host_prep.sh || { echo "prep failed"; exit 1; }
SSHO=(-o StrictHostKeyChecking=accept-new -i "$KEY"); rsh() { ssh "${SSHO[@]}" "ubuntu@$IP" "$@"; }
rsh 'cd ~/swarm && ENDPOINT_LLAMA=http://127.0.0.1:8000/v1 ENDPOINT_MINITAUR=http://127.0.0.1:8001/v1 MUR=$HOME/bin/mur PEOPLE=2 CONC=6 RUN=runs/slice MURMUR_TRACE_RECORDS=on_failure MURMUR_CAPSULE_OMIT=all ./run_waves.sh 2>&1 | tail -8' | tee "$OUT/slice.txt"
rsh 'cd ~/swarm && chmod +x infra/*.sh harness/*.sh && STAGES="${STAGES:-scope B-cache A-launch}" nohup bash infra/phase0.sh > ~/phase0.out 2>&1 < /dev/null &'
echo "phase0 started on $IP"
while true; do
  sleep 60
  rsync -az --exclude wd --exclude capsule --exclude work -e "ssh ${SSHO[*]}" "ubuntu@$IP":~/swarm/runs/phase0/ "$OUT/" >/dev/null 2>&1
  tail -n 1 "$OUT/stages.log" 2>/dev/null
  grep -q "ALL DONE" "$OUT/stages.log" 2>/dev/null && break
  rsh true 2>/dev/null || { echo "VM not answering"; break; }
done
rsync -az --exclude wd --exclude capsule --exclude work -e "ssh ${SSHO[*]}" "ubuntu@$IP":~/swarm/runs/phase0/ "$OUT/"; rsync -az -e "ssh ${SSHO[*]}" "ubuntu@$IP":~/vllm-llama.log "ubuntu@$IP":~/vllm-minitaur.log "$OUT/" 2>/dev/null
echo "phase0 results in $OUT"
