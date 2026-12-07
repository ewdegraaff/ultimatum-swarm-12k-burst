#!/usr/bin/env bash
# Hosts are already prepared and up: rehearsal, then the recorded run, then terminate every host (whatever happens).
set -uo pipefail
cd "$(dirname "$0")/.."
N="${N:-4}"; TAG="${TAG:-mh-rec}"; export N
cleanup() { python3 -I infra/fleet.py down --all >> runs/mh_all.log 2>&1; echo "$(date -u +%FT%TZ) all hosts terminated" >> runs/mh_all.log; }
trap cleanup EXIT
say() { echo "$(date -u +%FT%TZ) $*" | tee -a runs/mh_all.log; }
infra/keepalive.sh $$ &
infra/spot_guard.sh $$ &
say "rehearsal (200 people)"
KEEP=1 TAG=${TAG}-rehearsal2 PEOPLE=200 CONC=50 ORDER=person infra/mh_run.sh >> runs/mh_all.log 2>&1
grep -q "merged results" runs/${TAG}-rehearsal2/mh.log || { say "rehearsal did not merge, stopping"; exit 1; }
say "recorded run"
TAG=$TAG ORDER=person infra/mh_run.sh >> runs/mh_all.log 2>&1
say "finished, see runs/$TAG"
