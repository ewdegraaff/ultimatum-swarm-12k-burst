#!/usr/bin/env bash
# While the driver PID ($1) lives, tell every running fleet host once a minute that work is pending, so its idle reaper
# (infra/fleet.py REAPER) does not end a prepared host that is waiting for slower hosts. Stops by itself when the driver ends.
cd "$(dirname "$0")/.."
KEY=infra/.keys/${PROJECT_TAG:-ultimatum-swarm}-key.pem
while kill -0 "$1" 2>/dev/null; do
  for ip in $(python3 -I -c "import json;[print(v['ip']) for v in json.load(open('infra/fleet/state.json')).values() if v.get('ip') and not v.get('ended')]" 2>/dev/null); do
    ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 -i "$KEY" "ubuntu@$ip" 'sudo touch /run/swarm-keepalive' >/dev/null 2>&1 &
  done; sleep 60
done
