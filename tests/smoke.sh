#!/usr/bin/env bash
# Plumbing check with no AWS and no GPU: 2 people x 6 offers x 3 waves, answered by a stub model.
# Proves mur, the driver, the manifest, the prompts and the scoring work on this machine.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(uname -s)" = Linux ] || { echo "tests/smoke.sh needs Linux: capsules use sealed containment (a Linux mount namespace), so on $(uname -s) every capsule fails."
  echo "Run it on the GPU machine: the real run (infra/run.sh, infra/run_on_host.sh) does the same check first, as its slice stage."; exit 1; }
command -v mur >/dev/null || { echo "mur is not installed: curl -fsSL https://install.murmur.rs | sh (needs 0.14.0 or later)"; exit 1; }
have="$(mur version | awk 'NR==1{print $2}' | sed 's/-.*//')"
awk -v a="$have" 'BEGIN { split(a, x, "."); exit !(x[1] > 0 || x[2] >= 14) }' ||
  { echo "mur $have is too old: need 0.14.0 or later (update: curl -fsSL https://install.murmur.rs | sh)"; exit 1; }
echo "mur $have"
RUN="$(mktemp -d)/smoke"
PEOPLE=2 CONC=6 RUN="$RUN" ./run_waves.sh
python3 -I - "$RUN" <<'EOF'
import json, sys
run = sys.argv[1]
s = json.load(open(f"{run}/summary.json"))["waves"]
assert sorted(s) == ["A", "B", "C"], sorted(s)
for w, d in s.items():
    assert d["valid"] == d["capsules"] == 12, (w, d)
for w in "ABC":
    a = json.load(open(f"{run}/{w}/audit.json"))
    task = a["task_sample"][0]["task"]
    assert ("Profile:" in task) == (w == "B"), w          # only wave B gets a persona
    assert "[Capsule]" not in task and "[Capsule]" not in a["manifest"], w
print("smoke test passed: 36 of 36 capsules valid, personas only in wave B")
EOF
