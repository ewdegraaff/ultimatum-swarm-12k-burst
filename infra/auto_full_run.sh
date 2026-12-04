#!/usr/bin/env bash
# Unattended run on AWS: find a GPU VM, run the experiment on it, pull the results back and ALWAYS terminate the VM
# (also on any failure). infra/run.sh calls this; it starts a paid VM only with CONFIRM=1.
#   1. wait until the vCPU quota allows the instance type and capacity exists, then start the VM (infra/up.sh)
#   2. bootstrap it, run the stages and pull the results to runs/vm-<type>[-RUN_SUFFIX]/ (infra/run_on_host.sh)
#   3. terminate the VM
# Use:  infra/run.sh, which calls this. Progress: tail -f infra/auto.log
# Env:  CHOICES ("g6e.16xlarge:64": instance type:vCPUs it needs)  REGIONS  ONDEMAND (0|1)  STAGES ("slice full")
#       MAX_WAIT_HOURS (72)  MAX_RUN_HOURS (6, also the VM's own shutdown timer)  POLL_S (300)
#       FULL_CONC (200)  FULL_RECORDS (on_failure)  FULL_OMIT (all)  RUN_SUFFIX  WAVES ("A B C")
set -uo pipefail
cd "$(dirname "$0")/.."
[ "${CONFIRM:-}" = 1 ] || { echo "auto_full_run.sh starts a paid VM only with CONFIRM=1 (see START_HERE.md)"; exit 3; }
REGIONS="${REGIONS:-us-east-1 us-east-2 us-west-2}"; MAX_WAIT_HOURS="${MAX_WAIT_HOURS:-72}"; MAX_RUN_HOURS="${MAX_RUN_HOURS:-6}"; POLL_S="${POLL_S:-300}"
ONDEMAND="${ONDEMAND:-0}"; QCODE=L-3819A6DF; CHOICES="${CHOICES:-g6e.16xlarge:64}"; LOG=infra/auto.log; KEY=infra/.keys/${PROJECT_TAG:-ultimatum-swarm}-key.pem
log() { echo "$(date -u +%FT%TZ) $*" | tee -a "$LOG" >/dev/null; }
LAUNCHED=0
cleanup() {
  if [ "$LAUNCHED" = 1 ]; then log "terminating VM"; infra/down.sh --keep-key >> "$LOG" 2>&1; log "teardown finished"; fi
}
trap cleanup EXIT

if [ "$ONDEMAND" = 1 ]; then QCODE=L-DB2E81BA; MAX_RUN_HOURS="${MAX_RUN_HOURS_OD:-2}"; export MARKET=ondemand; fi
log "auto run started (ondemand=$ONDEMAND, quota $QCODE, max run ${MAX_RUN_HOURS}h): regions [$REGIONS], choices [$CHOICES]"
END=$(( $(date +%s) + MAX_WAIT_HOURS * 3600 ))
while true; do
  # one pass over every choice and region
  for CHOICE in $CHOICES; do
    ITYPE=${CHOICE%%:*}; NEED=${CHOICE##*:}
    for REGION in $REGIONS; do
      Q=$(aws service-quotas get-service-quota --service-code ec2 --quota-code $QCODE --region "$REGION" --query Quota.Value --output text 2>/dev/null | tail -1)
      if awk -v q="$Q" -v n="$NEED" 'BEGIN{exit !(q+0>=n)}'; then
        log "$REGION quota is $Q, trying to start $ITYPE"
        # Zones that offer the type, cheapest spot price first (the price scripts/preflight.sh shows), else a to d.
        ZONES=$(aws ec2 describe-spot-price-history --region "$REGION" --instance-types "$ITYPE" --product-descriptions Linux/UNIX \
          --start-time "$(date -u +%FT%TZ)" --query 'SpotPriceHistory[].[SpotPrice,AvailabilityZone]' --output text 2>/dev/null \
          | sort -n | awk '!seen[$2]++ {print $2}')
        [ -n "$ZONES" ] || ZONES="${REGION}a ${REGION}b ${REGION}c ${REGION}d"
        for Z in $ZONES; do
          REGION="$REGION" AZ="$Z" ITYPE="$ITYPE" MAX_HOURS="$MAX_RUN_HOURS" infra/up.sh >> "$LOG" 2>&1
          [ -f infra/state.json ] && break
        done
        if [ -f infra/state.json ]; then LAUNCHED=1; break 3; fi
        log "no $ITYPE capacity in any $REGION zone"
      else
        log "$REGION quota $Q, $ITYPE needs $NEED"
      fi
    done
  done
  [ "$(date +%s)" -gt "$END" ] && { log "gave up waiting after $MAX_WAIT_HOURS h"; exit 2; }
  sleep "$POLL_S"
done

IP=$(python3 -I -c "import json;print(json.load(open('infra/state.json'))['ip'])")
T0=$(date +%s); log "VM up at $IP ($(cat infra/state.json))"
TAG="vm-${ITYPE//./-}${RUN_SUFFIX:+-$RUN_SUFFIX}"
sleep 40
HOST="ubuntu@$IP" SSH_KEY="$KEY" TAG="$TAG" T0="$T0" MAX_RUN_HOURS="$MAX_RUN_HOURS" LOG="$LOG" \
  CONFIRM=1 PREFLIGHT=0 KEEP_SERVING=1 infra/run_on_host.sh >> "$LOG" 2>&1
