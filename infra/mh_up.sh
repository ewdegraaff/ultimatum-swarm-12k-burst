#!/usr/bin/env bash
# Bring up and prepare hosts s${FIRST:-1}..s{N-1} in parallel. Each host hunts for spot for up to an hour,
# then falls back to on-demand for itself only (infra/fleet.py). Prints nothing secret.
# Env: FIRST (1; 0 starts every host)  N (4)  TYPE (g6e.8xlarge)  MAX_HOURS (2)
set -uo pipefail
cd "$(dirname "$0")/.."
N="${N:-4}"; TYPE="${TYPE:-g6e.8xlarge}"; KEY=infra/.keys/${PROJECT_TAG:-ultimatum-swarm}-key.pem; mkdir -p runs/prep
for i in $(seq ${FIRST:-1} $((N - 1))); do
  ( python3 -I infra/fleet.py up "s$i" "$TYPE" --max-hours "${MAX_HOURS:-2}" > "runs/prep/up-s$i.log" 2>&1 \
    && IP=$(python3 -I -c "import json;print(json.load(open('infra/fleet/state.json'))['s$i']['ip'])") \
    && HOST=ubuntu@$IP SSH_KEY=$KEY LOGDIR=runs/prep/s$i infra/host_prep.sh; echo "s$i prep rc=$?" >> runs/prep/mh_up.log ) &
done; wait; cat runs/prep/mh_up.log
