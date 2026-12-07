#!/usr/bin/env bash
# While the driver PID ($1) lives: if AWS takes back a spot host of the fleet, start an on-demand host under the same name
# and prepare it (the operator's rule: a guaranteed run of all hosts is worth more than the spot discount).
cd "$(dirname "$0")/.."
KEY=infra/.keys/${PROJECT_TAG:-ultimatum-swarm}-key.pem
while kill -0 "$1" 2>/dev/null; do
  python3 -I - <<'P' > /tmp/spot_guard_gone.$$ 2>/dev/null
import json, subprocess
st = json.load(open("infra/fleet/state.json"))
for n, v in st.items():
    if v.get("ended") or v["market"] != "spot": continue
    r = subprocess.run(["aws","ec2","describe-instances","--instance-ids",v["id"],"--region",v["region"],"--query","Reservations[0].Instances[0].State.Name","--output","text"],capture_output=True,text=True)
    if r.stdout.strip() in ("shutting-down","terminated","stopping","stopped"): print(n)
P
  for h in $(cat /tmp/spot_guard_gone.$$); do
    echo "$(date -u +%FT%TZ) spot host $h was taken back, replacing it on-demand" | tee -a runs/mh_all.log
    python3 -I infra/fleet.py mark-ended "$h"
    sed -i "/^$h prep rc=0/d" runs/prep/mh_up.log runs/prep/mh_up2.log 2>/dev/null
    ( python3 -I infra/fleet.py up "$h" g6e.8xlarge --spot-window-min 0 --max-hours 2 > "runs/prep/up-$h.log" 2>&1 \
      && IP=$(python3 -I -c "import json;print(json.load(open('infra/fleet/state.json'))['$h']['ip'])") \
      && HOST=ubuntu@$IP SSH_KEY=$KEY LOGDIR=runs/prep/$h infra/host_prep.sh; echo "$h prep rc=$?" >> runs/prep/mh_up2.log ) &
  done
  sleep 45
done
