#!/usr/bin/env bash
# Run the experiment on a Linux GPU machine you can reach with ssh: your own server, a VM at any provider, or the AWS VM
# that infra/auto_full_run.sh starts. It bootstraps the machine (infra/bootstrap.sh), runs infra/remote_runall.sh there,
# copies the results to runs/$TAG/ while it runs (each wave as soon as it finishes) and stops the model servers. It never
# creates or deletes machines. Exit code 4: the machine stopped answering (a reclaimed spot VM); the waves copied so far stay.
# What the machine needs: scripts/preflight.sh host. It starts work only with CONFIRM=1, or after you type yes.
# Use:  HOST=user@address [SSH_KEY=path] CONFIRM=1 infra/run_on_host.sh [--background]    Progress: tail -f infra/auto.log
# Env:  HOST  SSH_KEY  HF_TOKEN  TAG (host-<time>)  STAGES ("slice full")  FULL_CONC (200)  FULL_RECORDS (on_failure)
#       WAVES ("A B C": run only these waves, e.g. after an interruption)  FULL_OMIT (all)  MAX_RUN_HOURS (6: then pull what exists)  KEEP_SERVING (0: stop the model servers at the end)
set -uo pipefail
cd "$(dirname "$0")/.."
: "${HOST:?set HOST=user@address}"
LOG="${LOG:-infra/auto.log}"
log() { l="$(date -u +%FT%TZ) $*"; echo "$l" >> "$LOG"; [ -t 1 ] && echo "$l"; true; }
if [ "${CONFIRM:-}" != 1 ]; then
  if [ -t 0 ]; then
    printf 'This installs mur, vLLM and both models on %s and runs the experiment there. Type yes to go on: ' "$HOST"
    read -r answer; [ "$answer" = yes ] || { echo "stopped"; exit 3; }
  else echo "run_on_host.sh starts work on $HOST only with CONFIRM=1 (see START_HERE.md)"; exit 3; fi
fi
if [ "${PREFLIGHT:-1}" = 1 ]; then
  scripts/preflight.sh host >> "$LOG" 2>&1 || { log "preflight failed: run HOST=$HOST scripts/preflight.sh host"; echo "preflight failed: run HOST=$HOST scripts/preflight.sh host" >&2; exit 1; }
fi
if [ "${1:-}" = --background ]; then
  export CONFIRM=1 PREFLIGHT=0
  # Detach into a new session (portable: macOS has no setsid command), so the run outlives this terminal.
  python3 -I -c 'import os, sys
if os.fork(): sys.exit(0)
os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' infra/run_on_host.sh </dev/null >/dev/null 2>&1
  echo "running in the background; progress: tail -f infra/auto.log"; exit 0
fi
SSHO=(-o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -o ConnectTimeout=15); [ -n "${SSH_KEY:-}" ] && SSHO+=(-i "$SSH_KEY")
rsh() { ssh "${SSHO[@]}" "$HOST" "$@"; }
pull() { rsync -az -e "ssh $(printf '%q ' "${SSHO[@]}")" --exclude wd --exclude capsule "$HOST":~/swarm/runs/$TAG/ $R/ >> "$LOG" 2>&1; }
export HOST SSH_KEY="${SSH_KEY:-}"
MAX_RUN_HOURS="${MAX_RUN_HOURS:-6}"; T0="${T0:-$(date +%s)}"
TAG="${TAG:-host-$(date -u +%Y%m%dT%H%MZ)}"; R=runs/$TAG; mkdir -p "$R"
log "run on $HOST, results to $R"; LOST=0

B=infra/bootstrap.sh
for s in sync token delegate; do $B $s >> $R/bootstrap-$s.log 2>&1 || log "bootstrap $s returned non zero"; done
$B mur > $R/bootstrap-mur.log 2>&1 & P1=$!
$B vllm > $R/bootstrap-vllm.log 2>&1 & P2=$!
wait $P1; wait $P2
rsh 'test -x ~/bin/mur && ~/bin/mur version | head -1; test -x ~/venv/bin/vllm && echo vllm ok' >> "$LOG" 2>&1
$B models > $R/bootstrap-models.log 2>&1 || log "bootstrap models returned non zero"
$B serve > $R/bootstrap-serve.log 2>&1
log "waiting for both model servers"
UP=0
for i in $(seq 1 180); do
  if rsh 'curl -sf localhost:8000/v1/models >/dev/null && curl -sf localhost:8001/v1/models >/dev/null' 2>/dev/null; then UP=1; break; fi
  sleep 10
done
if [ "$UP" = 1 ]; then
  log "models up after $(( $(date +%s) - T0 )) s, starting the run"
  $B sync >> $R/bootstrap-sync.log 2>&1
  rsh "chmod +x ~/swarm/infra/remote_runall.sh; STAGES='${STAGES:-slice full}' WAVES='${WAVES:-A B C}' TAG=$TAG FULL_CONC='${FULL_CONC:-200}' FULL_RECORDS='${FULL_RECORDS:-on_failure}' FULL_OMIT='${FULL_OMIT:-all}' nohup ~/swarm/infra/remote_runall.sh > ~/runall.out 2>&1 < /dev/null &"
  FAILS=0
  while true; do
    sleep 60
    [ $(( $(date +%s) - T0 )) -gt $(( (MAX_RUN_HOURS * 3600) - 1200 )) ] && { log "time budget nearly used, pulling what exists"; break; }
    if ! rsh true 2>/dev/null; then
      FAILS=$((FAILS + 1))
      [ "$FAILS" -ge 5 ] && { log "the machine has not answered for 5 minutes (a spot VM may have been reclaimed)"; LOST=1; break; }
      continue
    fi
    FAILS=0
    pull   # a wave's answers.jsonl appears when the wave finishes, so finished waves are kept even if the machine goes away
    if rsh "grep -q 'ALL DONE' ~/swarm/runs/$TAG/stages.log" 2>/dev/null; then log "remote run finished"; break; fi
    rsh "tail -n 1 ~/swarm/runs/$TAG/stages.log" 2>/dev/null | sed 's/^/stage: /' | tail -1 | while read -r l; do log "$l"; done
  done
else
  log "model servers did not come up, pulling logs only"
fi

if [ "$LOST" = 0 ]; then
  log "pulling results"
  rsh "cp ~/vllm-llama.log ~/vllm-minitaur.log ~/runall.out ~/swarm/runs/$TAG/ 2>/dev/null; journalctl --user --no-pager -n 3000 > ~/swarm/runs/$TAG/user-journal-tail.log 2>&1; true"
  pull
  if [ "${KEEP_SERVING:-0}" != 1 ]; then rsh 'pkill -f "[v]llm serve"; true'; log "model servers stopped"; fi
fi
if [ -d "$R/full" ]; then
  done_w=""; todo_w=""
  for W in ${WAVES:-A B C}; do
    if [ -s "$R/full/$W/wave.json" ]; then done_w="$done_w $W"; else todo_w="$todo_w $W"; fi
  done
  log "full stage: waves finished:${done_w:- none}; not finished:${todo_w:- none}"
  [ -n "$todo_w" ] && log "rerun the unfinished ones with WAVES=\"${todo_w# }\" (START_HERE.md, step 7)"
fi
log "results in $R, $(( ($(date +%s) - T0) / 60 )) min on $HOST"
[ "$LOST" = 0 ] || exit 4
