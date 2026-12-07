#!/usr/bin/env bash
# Same as run_waves.sh for the real models, but the capsules are launched by harness/xargs_burst.py (xargs -P) and there
# is no scoring: it measures launch speed. Env: WAVES PEOPLE CONC MUR RUN ENDPOINT_LLAMA ENDPOINT_MINITAUR DATA
set -euo pipefail
cd "$(dirname "$0")/.."
PEOPLE="${PEOPLE:-2058}"; CONC="${CONC:-200}"; MUR="${MUR:-mur}"; DATA="${DATA:-data}"; : "${RUN:?}"; mkdir -p "$RUN"
python3 -I harness/build_data.py "$DATA" "$RUN/people.jsonl" --n "$PEOPLE"
for W in ${WAVES:-A}; do
  EP="$ENDPOINT_LLAMA"; [ "$W" = C ] && EP="$ENDPOINT_MINITAUR"
  python3 -I harness/xargs_burst.py --wave "$W" --people "$RUN/people.jsonl" --run-dir "$RUN" --endpoint "$EP" --mur "$MUR" --concurrency "$CONC"
done
