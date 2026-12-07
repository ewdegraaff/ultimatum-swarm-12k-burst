#!/usr/bin/env bash
# Prepare one GPU VM from nothing to "both models serving": copy the repo, token, delegation, mur, vLLM, models, serve.
# Use:  HOST=ubuntu@IP SSH_KEY=path LOGDIR=dir infra/host_prep.sh        Exit 0 only when both model servers answer.
set -uo pipefail
cd "$(dirname "$0")/.."
: "${HOST:?}"; : "${SSH_KEY:?}"; L="${LOGDIR:-runs/prep}"; mkdir -p "$L"; export HOST SSH_KEY
SSHO=(-o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -o ConnectTimeout=15 -i "$SSH_KEY")
rsh() { ssh "${SSHO[@]}" "$HOST" "$@"; }
for i in $(seq 1 30); do rsh true 2>/dev/null && break; sleep 10; done
B=infra/bootstrap.sh
for s in sync token delegate; do $B $s >> "$L/prep-$s.log" 2>&1 || echo "bootstrap $s returned non zero" >> "$L/prep.log"; done
$B mur > "$L/prep-mur.log" 2>&1 & P1=$!
$B vllm > "$L/prep-vllm.log" 2>&1 & P2=$!
wait $P1; wait $P2
$B models > "$L/prep-models.log" 2>&1 || echo "bootstrap models returned non zero" >> "$L/prep.log"
$B serve > "$L/prep-serve.log" 2>&1
for i in $(seq 1 180); do
  if rsh 'curl -sf localhost:8000/v1/models >/dev/null && curl -sf localhost:8001/v1/models >/dev/null' 2>/dev/null; then
    echo "$(date -u +%FT%TZ) both servers up on $HOST" >> "$L/prep.log"; exit 0; fi
  sleep 10
done
echo "$(date -u +%FT%TZ) servers did not come up on $HOST" >> "$L/prep.log"; exit 1
