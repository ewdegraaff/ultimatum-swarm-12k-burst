#!/usr/bin/env bash
# Build the people, run waves A, B and C, score them. One `mur run` per person and offer.
#
#   ./run_waves.sh                         stub model (no GPU, no AWS): proves the plumbing; PEOPLE=2058 makes it a launch burst
#   ENDPOINT_LLAMA=http://127.0.0.1:8000/v1 ENDPOINT_MINITAUR=http://127.0.0.1:8001/v1 ./run_waves.sh   real models
#
# Env: WAVES ("A B C")  PEOPLE (2; 2058 = the full 12,348 capsules per wave)  CONC (12, capsules in flight)
#      RETRIES (3, relaunches after a refusal)  MUR (mur)  RUN (runs/<timestamp>)  DATA (data)
#      SHARD (I/N: launch only this host's share of the people)  ORDER (person|blocked)  START_AT (epoch barrier)  SKIP_SCORE (1)
set -euo pipefail
cd "$(dirname "$0")"
PEOPLE="${PEOPLE:-2}"; CONC="${CONC:-12}"; MUR="${MUR:-mur}"; DATA="${DATA:-data}"
RUN="${RUN:-runs/$(date -u +%Y%m%dT%H%M%SZ)}"; mkdir -p "$RUN"
[ -f "$DATA/wave1_3_response.csv" ] || { echo "no $DATA/wave1_3_response.csv: run scripts/fetch_data.sh first"; exit 1; }
python3 -I harness/build_data.py "$DATA" "$RUN/people.jsonl" --n "$PEOPLE"
# Waves A and B use the Llama endpoint, wave C the Minitaur endpoint. ENDPOINT sets both.
MODE=real; EPL="${ENDPOINT_LLAMA:-${ENDPOINT:-}}"; EPM="${ENDPOINT_MINITAUR:-${ENDPOINT:-}}"
if [ -z "$EPL" ] || [ -z "$EPM" ]; then
  MODE=stub; PORT="${STUB_PORT:-8801}"; EPL="http://127.0.0.1:$PORT/v1"; EPM="$EPL"
  python3 -I harness/stub_openai.py --port "$PORT" --log "$RUN/stub.jsonl" >/dev/null 2>&1 & STUB=$!
  trap 'kill $STUB 2>/dev/null || true' EXIT; sleep 1
fi
echo "mode=$MODE llama=$EPL minitaur=$EPM run=$RUN" | tee "$RUN/mode.txt"
for W in ${WAVES:-A B C}; do
  EP="$EPL"; [ "$W" = C ] && EP="$EPM"
  python3 -I harness/launch.py --wave "$W" --people "$RUN/people.jsonl" --run-dir "$RUN" --endpoint "$EP" \
    --mur "$MUR" --concurrency "$CONC" --retries "${RETRIES:-3}" \
    ${SHARD:+--shard "$SHARD"} ${ORDER:+--order "$ORDER"} ${START_AT:+--start-at "$START_AT"}
done
[ "${SKIP_SCORE:-}" = 1 ] || python3 -I harness/score.py "$RUN/people.jsonl" "$RUN"
echo "results in $RUN (mode=$MODE)"
