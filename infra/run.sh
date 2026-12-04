#!/usr/bin/env bash
# One command for the whole run: hunt for a GPU machine and run the simulation on it the moment one is available.
# Each round tries a spot instance, then an on-demand one (needs ONDEMAND quota), and the loop repeats until a machine
# starts or MAX_HOURS have passed. The run, the pull of the results and the teardown are done by infra/auto_full_run.sh,
# which always terminates the VM.
# Hunting costs nothing; a started VM is billed until it terminates, at the latest after MAX_RUN_HOURS.
# A paid VM starts only with CONFIRM=1, or after you type yes; scripts/preflight.sh aws must pass first.
# Use:  CONFIRM=1 infra/run.sh --background       Progress: tail -f infra/auto.log   (without --background it stays in front)
# Env:  CHOICES ("g6e.16xlarge:64" = instance type:vCPUs it needs)  REGIONS  STAGES ("slice full")  RUN_SUFFIX ("run")
#       SPOT_ONLY (0; 1 never falls back to on-demand)  WAVES ("A B C": run only these waves)  RUN_SUFFIX names the results folder
#       MAX_HOURS (12, how long to hunt)  MAX_RUN_HOURS (2, the VM's lifetime)  plus everything auto_full_run.sh reads
cd "$(dirname "$0")/.."
export CHOICES="${CHOICES:-g6e.16xlarge:64}" STAGES="${STAGES:-slice full}" RUN_SUFFIX="${RUN_SUFFIX:-run}"
export REGIONS="${REGIONS:-us-east-1 us-east-2 us-west-2}"
MAX_HOURS="${MAX_HOURS:-12}"; RUN_HOURS="${MAX_RUN_HOURS:-2}"; END=$(( $(date +%s) + MAX_HOURS * 3600 ))
log() { echo "$(date -u +%FT%TZ) run.sh: $*" >> infra/auto.log; }
if [ "${CONFIRM:-}" != 1 ]; then
  if [ -t 0 ]; then
    printf 'This starts a paid AWS GPU VM (%s) for up to %s h. Type yes to go on: ' "$CHOICES" "$RUN_HOURS"
    read -r answer; [ "$answer" = yes ] || { echo "stopped"; exit 3; }
  else echo "run.sh starts a paid VM only with CONFIRM=1 (see START_HERE.md)"; exit 3; fi
fi
export CONFIRM=1
if [ "${PREFLIGHT_DONE:-}" != 1 ] && ! scripts/preflight.sh aws >> infra/auto.log 2>&1; then
  log "preflight failed: run scripts/preflight.sh aws"; echo "preflight failed: run scripts/preflight.sh aws" >&2; exit 1
fi
if [ "${1:-}" = --background ]; then
  export PREFLIGHT_DONE=1
  # Detach into a new session (portable: macOS has no setsid command), so the run outlives this terminal.
  python3 -I -c 'import os, sys
if os.fork(): sys.exit(0)
os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' infra/run.sh </dev/null >/dev/null 2>&1
  echo "running in the background; progress: tail -f infra/auto.log"; exit 0
fi
log "started, hunting [$CHOICES] for up to ${MAX_HOURS} h, VM lifetime ${RUN_HOURS} h"
while [ "$(date +%s)" -lt "$END" ]; do
  MAX_WAIT_HOURS=0 MAX_RUN_HOURS="$RUN_HOURS" infra/auto_full_run.sh; RC=$?
  [ $RC -ne 2 ] && { log "spot round ended rc=$RC"; exit $RC; }
  [ "${SPOT_ONLY:-0}" = 1 ] && { sleep 120; continue; }
  ONDEMAND=1 MAX_WAIT_HOURS=0 MAX_RUN_HOURS_OD="$RUN_HOURS" infra/auto_full_run.sh; RC=$?
  [ $RC -ne 2 ] && { log "on-demand round ended rc=$RC"; exit $RC; }
  sleep 120
done
log "gave up after ${MAX_HOURS} h: no capacity"
exit 2
