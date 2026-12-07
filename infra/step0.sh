#!/usr/bin/env bash
# Step 0: one GPU host (spot first for up to an hour, then on-demand), prepared, then reproduce and diagnose the
# `mur install` failure that broke the Phase 0 A-launch stage. Results in runs/step0/. The driver ends the host when done.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT=runs/step0; mkdir -p "$OUT"; KEY=infra/.keys/${PROJECT_TAG:-ultimatum-swarm}-key.pem
cleanup() { kill ${KA:-} 2>/dev/null; python3 -I infra/fleet.py down --all >> "$OUT/down.log" 2>&1; }
trap cleanup EXIT
python3 -I infra/fleet.py up s0 g6e.8xlarge --max-hours 1.5 | tee "$OUT/up.log" || exit 1
IP=$(python3 -I -c "import json;print(json.load(open('infra/fleet/state.json'))['s0']['ip'])")
SSHO=(-o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -i "$KEY"); rsh() { ssh "${SSHO[@]}" "ubuntu@$IP" "$@"; }
( while true; do rsh 'sudo touch /run/swarm-keepalive' 2>/dev/null; sleep 60; done ) & KA=$!
HOST=ubuntu@$IP SSH_KEY=$KEY LOGDIR=$OUT infra/host_prep.sh || { echo "prep failed"; exit 1; }
rsh 'export PATH=$HOME/bin:$PATH; cd ~/swarm; mkdir -p /tmp/ins && cd /tmp/ins
for i in 1 2 3 4 5; do echo "--- install try $i $(date -u +%T)"; mur install murmur/driver-vllm@0.1.0 2>&1 | tail -15; echo "rc=${PIPESTATUS[0]}"; sleep 1; done
echo "--- one small wave A run, then install again"
cd ~/swarm && ENDPOINT_LLAMA=http://127.0.0.1:8000/v1 ENDPOINT_MINITAUR=http://127.0.0.1:8001/v1 MUR=$HOME/bin/mur PEOPLE=60 CONC=60 RUN=runs/s0a WAVES=A MURMUR_TRACE_RECORDS=on_failure MURMUR_CAPSULE_OMIT=all SKIP_SCORE=1 bash infra/full_delegated.sh 2>&1 | tail -3
cd /tmp/ins; for i in 1 2 3; do echo "--- install after run $i $(date -u +%T)"; mur install murmur/driver-vllm@0.1.0 2>&1 | tail -15; echo "rc=${PIPESTATUS[0]}"; sleep 1; done
echo "--- tokens / config"; ls -la ~/.murmur 2>&1 | head; df -h / | tail -1; ulimit -n' > "$OUT/diagnosis.txt" 2>&1
echo "step0 done"
