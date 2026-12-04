#!/usr/bin/env bash
# Runs ON the VM once both models are serving (started by infra/auto_full_run.sh). Stages, in this order:
#   slice  2 people x 6 offers x 3 waves on the real models: a quick check of the whole path
#   full   2,058 people x 6 offers x 3 waves = 37,044 capsules, launched through a delegated parent cgroup
#   sweep  wave A alone at several in-flight settings (SWEEP_CONC), to see how the launch rate depends on it
# Env: STAGES ("slice full")  WAVES ("A B C": the waves the slice and full stages run)  TAG  FULL_CONC (200)  FULL_RECORDS (on_failure)  FULL_OMIT (all)  SWEEP_CONC ("100 200 300 400 600")
# A failed stage does not stop the next one. Progress is in runs/$TAG/stages.log; the last line says ALL DONE.
cd ~/swarm || exit 1
export ENDPOINT_LLAMA=http://127.0.0.1:8000/v1 ENDPOINT_MINITAUR=http://127.0.0.1:8001/v1
export MUR=$HOME/bin/mur PATH=$HOME/bin:$PATH
O=runs/${TAG:-run}; mkdir -p "$O"
STAGES="${STAGES:-slice full}"
want() { case " $STAGES " in *" $1 "*) return 0;; *) return 1;; esac; }
run() { name="$1"; shift; echo "$(date -u +%FT%TZ) START $name" >> "$O/stages.log"; "$@" > "$O/$name.out" 2>&1; echo "$(date -u +%FT%TZ) END $name rc=$?" >> "$O/stages.log"; }
REC="${FULL_RECORDS:-on_failure}"; OMIT="${FULL_OMIT:-all}"

{ nproc; free -g | sed -n 2p; nvidia-smi --query-gpu=name,memory.total,memory.used --format=csv,noheader; "$MUR" version | head -2; ~/venv/bin/vllm --version; } > "$O/env.txt" 2>&1

want slice && run slice env RUN="$O/slice" MURMUR_TRACE_RECORDS="$REC" MURMUR_CAPSULE_OMIT="$OMIT" ./run_waves.sh
want full && run full env PEOPLE=2058 CONC="${FULL_CONC:-200}" RETRIES=6 RUN="$O/full" \
  MURMUR_TRACE_RECORDS="$REC" MURMUR_CAPSULE_OMIT="$OMIT" bash infra/full_delegated.sh
if want sweep; then
  i=0
  for C in ${SWEEP_CONC:-100 200 300 400 600}; do
    i=$((i+1))
    run "sweep-$i-c$C" env WAVES=A PEOPLE=2058 CONC="$C" RETRIES=6 RUN="$O/sweep-$i-c$C" \
      MURMUR_TRACE_RECORDS="$REC" MURMUR_CAPSULE_OMIT="$OMIT" bash infra/full_delegated.sh
  done
fi
echo "$(date -u +%FT%TZ) ALL DONE" >> "$O/stages.log"
