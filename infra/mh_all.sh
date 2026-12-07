#!/usr/bin/env bash
# The whole multi-host study from agape, unattended and self-cleaning:
#   1. bring up and prepare N hosts in parallel (each: spot hunt up to an hour, then on-demand), 2. a small rehearsal
#   (clocks, barrier, merge), 3. the recorded run. The hosts are terminated when this script ends, whatever happens.
# Env: N (4)  TAG (mh-rec)  ORDER (person)  Output: runs/<TAG>/ (merged scores, replay.js, shard-*/), runs/mh_all.log
set -uo pipefail
cd "$(dirname "$0")/.."
N="${N:-4}"; TAG="${TAG:-mh-rec}"; export N
cleanup() { python3 -I infra/fleet.py down --all >> runs/mh_all.log 2>&1; echo "$(date -u +%FT%TZ) all hosts terminated" >> runs/mh_all.log; }
trap cleanup EXIT
say() { echo "$(date -u +%FT%TZ) $*" | tee -a runs/mh_all.log; }
rm_prep() { : > runs/prep/mh_up.log 2>/dev/null; }; mkdir -p runs/prep; rm_prep
say "bringing up $N hosts"
FIRST=0 infra/mh_up.sh >> runs/mh_all.log 2>&1
ok=$(grep -c "prep rc=0" runs/prep/mh_up.log); say "prepared hosts: $ok of $N"
[ "$ok" = "$N" ] || { say "prep failed on some host, stopping (hosts are terminated)"; exit 1; }
say "rehearsal (200 people)"
KEEP=1 TAG=${TAG}-rehearsal PEOPLE=200 CONC=50 ORDER=person infra/mh_run.sh >> runs/mh_all.log 2>&1 || { say "rehearsal failed, stopping"; exit 1; }
grep -q "merged results" runs/${TAG}-rehearsal/mh.log || { say "rehearsal did not merge, stopping"; exit 1; }
say "recorded run"
TAG=$TAG ORDER=person infra/mh_run.sh >> runs/mh_all.log 2>&1
say "finished, see runs/$TAG"
