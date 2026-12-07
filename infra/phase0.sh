#!/usr/bin/env bash
# Runs ON a GPU VM after infra/bootstrap.sh has both models serving (the same one-GPU layout as the recorded run).
# Phase 0 of the speed-up study: no change to the mur binary. Results go to ~/swarm/runs/phase0/ (wd/ and capsule/ folders dropped).
#
#   B-cache   wave B, 2,058 people, three launch orders: person (adjacent offers, as recorded), warm (the same run again with the
#             prefix cache still full: the best the cache can do), blocked (offer 0 of 300 people, then offer 1, ...). The Llama
#             server restarts before each cold run so the cache starts empty. vLLM /metrics are recorded every second.
#   A-launch  wave A, same 12,348 capsules, launch.py or xargs -P, records and run folder on disk or on tmpfs, 200 or 100 in flight,
#             interleaved and repeated so host drift does not look like an effect.
#   scope     what this mur build offers for the launch route (mur doctor, help text), for the persistent-scope check.
# Env: STAGES ("scope B-cache A-launch")  REPS_A (2)  CONC (200)
cd ~/swarm || exit 1
export ENDPOINT_LLAMA=http://127.0.0.1:8000/v1 ENDPOINT_MINITAUR=http://127.0.0.1:8001/v1
export MUR=$HOME/bin/mur PATH=$HOME/bin:$HOME/venv/bin:/usr/local/cuda/bin:$PATH CUDA_HOME=/usr/local/cuda
O=$HOME/swarm/runs/phase0; mkdir -p "$O"; LOG="$O/stages.log"
STAGES="${STAGES:-scope B-cache A-launch}"; REPS_A="${REPS_A:-2}"; CONC="${CONC:-200}"
want() { case " $STAGES " in *" $1 "*) return 0;; *) return 1;; esac; }
say() { echo "$(date -u +%FT%TZ) $*" | tee -a "$LOG"; }
keep() { # copy the small result files of a run folder to the permanent place
  local src="$1" dst="$2"; mkdir -p "$dst"
  (cd "$src" && find . -type f \( -name '*.json' -o -name '*.jsonl' -o -name '*.log' -o -name '*.txt' -o -name '*.md' \) \
      -not -path '*/wd/*' -not -path '*/capsule/*' | while read -r f; do mkdir -p "$dst/$(dirname "$f")"; cp "$f" "$dst/$f"; done)
}
scrape_start() { python3 -I harness/scrape_vllm.py http://127.0.0.1:8000/metrics "$1.llama.jsonl" & S1=$!
                 python3 -I harness/scrape_vllm.py http://127.0.0.1:8001/metrics "$1.minitaur.jsonl" & S2=$!; }
scrape_stop() { kill $S1 $S2 2>/dev/null; wait $S1 $S2 2>/dev/null; }
restart_llama() {
  say "restart llama server (cold prefix cache)"
  pkill -f "[v]llm serve meta-llama" || true; sleep 5
  nohup ~/venv/bin/vllm serve meta-llama/Llama-3.1-8B-Instruct --served-model-name llama31-8b-instruct --host 127.0.0.1 --port 8000 \
    --gpu-memory-utilization 0.45 --max-model-len 8192 --enable-prefix-caching > ~/vllm-llama.log 2>&1 &
  for i in $(seq 1 180); do curl -sf http://127.0.0.1:8000/v1/models >/dev/null && { say "llama up after $((i*5)) s"; return 0; }; sleep 5; done
  say "llama did not come back"; return 1
}
# one run through the delegated unit; extra env as KEY=VAL arguments
go() { local name="$1" dir="$2"; shift 2
  say "START $name"; scrape_start "$O/$name"
  env RUN="$dir/$name" PEOPLE=2058 CONC="$CONC" RETRIES=6 MURMUR_TRACE_RECORDS=on_failure MURMUR_CAPSULE_OMIT=all SKIP_SCORE=1 "$@" \
      bash infra/full_delegated.sh > "$O/$name.out" 2>&1
  local rc=$?; scrape_stop; keep "$dir/$name" "$O/$name"; say "END $name rc=$rc: $(tail -1 "$O/$name.out")"; }

{ nproc; free -g | sed -n 2p; nvidia-smi --query-gpu=name,memory.total,memory.used --format=csv,noheader; "$MUR" version | head -2
  ~/venv/bin/vllm --version; grep -m1 'model name' /proc/cpuinfo; chronyc tracking 2>/dev/null | head -4; } > "$O/env.txt" 2>&1
say "phase0 start, stages: $STAGES"

if want scope; then
  say "scope: what this mur offers"
  { "$MUR" version; echo "--- mur --help"; "$MUR" --help; echo "--- mur run --help"; "$MUR" run --help
    echo "--- mur doctor --help"; "$MUR" doctor --help; } > "$O/scope.txt" 2>&1
  grep -inE "scope|persist|batch|delegat|parent|burst" "$O/scope.txt" > "$O/scope-grep.txt" 2>&1
  say "scope: $(wc -l < "$O/scope-grep.txt") matching lines (see scope-grep.txt)"
fi

if want B-cache; then
  restart_llama && go B-person-cold "$O/work" WAVES=B ORDER=person
  go B-person-warm "$O/work" WAVES=B ORDER=person
  restart_llama && go B-blocked-cold "$O/work" WAVES=B ORDER=blocked
  restart_llama && go B-person-cold-2 "$O/work" WAVES=B ORDER=person
  restart_llama && go B-blocked-cold-2 "$O/work" WAVES=B ORDER=blocked
fi

if want A-launch; then
  # warm-up so the first timed run is not the first launch since the models started
  go A-warmup "$O/work" WAVES=A
  for r in $(seq 1 "$REPS_A"); do
    go "A-launchpy-disk-c200-r$r" "$O/work" WAVES=A
    go "A-xargs-disk-c200-r$r" "$O/work" WAVES=A LAUNCH="bash harness/xargs_wave.sh"
    infra/tmpfs.sh on
    go "A-launchpy-tmpfs-c200-r$r" "$HOME/swarm/runs/tmp-work" WAVES=A
    go "A-xargs-tmpfs-c200-r$r" "$HOME/swarm/runs/tmp-work" WAVES=A LAUNCH="bash harness/xargs_wave.sh"
    go "A-launchpy-tmpfs-c100-r$r" "$HOME/swarm/runs/tmp-work" WAVES=A CONC=100
    infra/tmpfs.sh off
  done
fi
say "ALL DONE"
