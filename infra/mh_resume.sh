#!/usr/bin/env bash
# Continue the multi-host study after the spot hunt for some hosts was cut short: bring up the named hosts on-demand now
# (no spot window), prepare them, wait until all N hosts are prepared, then run the rehearsal and the recorded run.
# Hosts already up and prepared (listed in runs/prep/mh_up.log) are reused. Terminates every host when it ends.
# Env: OD_HOSTS ("s0 s1")  N (4)  TAG (mh-rec)
set -uo pipefail
cd "$(dirname "$0")/.."
N="${N:-4}"; TAG="${TAG:-mh-rec}"; KEY=infra/.keys/${PROJECT_TAG:-ultimatum-swarm}-key.pem; export N
cleanup() { python3 -I infra/fleet.py down --all >> runs/mh_all.log 2>&1; echo "$(date -u +%FT%TZ) all hosts terminated" >> runs/mh_all.log; }
trap cleanup EXIT
say() { echo "$(date -u +%FT%TZ) $*" | tee -a runs/mh_all.log; }
infra/keepalive.sh $$ & 
: > runs/prep/mh_up2.log
for h in ${OD_HOSTS:-s0 s1}; do
  ( python3 -I infra/fleet.py up "$h" g6e.8xlarge --spot-window-min 0 --max-hours 2 > "runs/prep/up-$h.log" 2>&1 \
    && IP=$(python3 -I -c "import json;print(json.load(open('infra/fleet/state.json'))['$h']['ip'])") \
    && HOST=ubuntu@$IP SSH_KEY=$KEY LOGDIR=runs/prep/$h infra/host_prep.sh; echo "$h prep rc=$?" >> runs/prep/mh_up2.log ) &
done
say "resume: on-demand for ${OD_HOSTS:-s0 s1}, waiting for all $N hosts to be prepared"
for t in $(seq 1 240); do   # up to 40 minutes
  ok=$(cat runs/prep/mh_up.log runs/prep/mh_up2.log 2>/dev/null | grep -c "prep rc=0")
  bad=$(cat runs/prep/mh_up2.log 2>/dev/null | grep -vc "prep rc=0")
  [ "$ok" -ge "$N" ] && break
  [ "$bad" -gt 0 ] && { say "an on-demand host failed to prepare, stopping"; exit 1; }
  sleep 10
done
[ "$ok" -ge "$N" ] || { say "hosts not ready in time, stopping"; exit 1; }
say "all $N hosts prepared; rehearsal (200 people)"
KEEP=1 TAG=${TAG}-rehearsal PEOPLE=200 CONC=50 ORDER=person infra/mh_run.sh >> runs/mh_all.log 2>&1
grep -q "merged results" runs/${TAG}-rehearsal/mh.log || { say "rehearsal did not merge, stopping"; exit 1; }
say "recorded run"
TAG=$TAG ORDER=person infra/mh_run.sh >> runs/mh_all.log 2>&1
say "finished, see runs/$TAG"
