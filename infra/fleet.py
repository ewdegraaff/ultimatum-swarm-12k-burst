#!/usr/bin/env python3
"""Start, track and stop several AWS VMs for the swarm, spot first, with a cost ledger and a hard ceiling.

  fleet.py up   NAME TYPE [--region us-west-2] [--spot-window-min 60] [--od-window-min 40] [--max-hours 4] [--vol-gb 200] [--az Z]
  fleet.py status
  fleet.py cost
  fleet.py down (--all | NAME ...)
  fleet.py watch [--ceiling 100] [--warn 80] [--every 60]     background guard: terminates everything at the ceiling

Policy per VM (decided by the operator): look for a spot instance for up to --spot-window-min (every zone of the region,
cheapest first, retrying every minute); if none starts in that window, switch to on-demand for that VM only.
A spot VM whose region's spot quota is too small for its size cannot be tried: that is recorded and on-demand follows at once.
Billing is estimated, not read from AWS (Cost Explorer lags a day): hours since launch x the rate known at launch
(spot: that zone's price then, plus 25%; on-demand: the Price List rate read 2026-12-05), plus a small disk allowance.
Every VM is tagged Project=ultimatum-swarm, is watched on the VM by a systemd reaper that powers it off (shutdown means terminate) at --max-hours or after 20 idle minutes, and
`watch` terminates all tagged VMs if the estimate reaches the ceiling. State: infra/fleet/state.json, ledger.jsonl.
AWS credentials come from the environment (AWS_PROFILE or AWS_*). Nothing here prints a secret.
"""
import argparse, json, os, subprocess, sys, tempfile, time, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
FLEET = os.path.join(HERE, "fleet")
STATE, LEDGER = os.path.join(FLEET, "state.json"), os.path.join(FLEET, "ledger.jsonl")
TAG = os.environ.get("PROJECT_TAG", "ultimatum-swarm")
KEYNAME = TAG + "-key"
KEYFILE = os.path.join(HERE, ".keys", KEYNAME + ".pem")
# On-demand USD/hour, Linux, shared tenancy, us-east-1 list price read from the AWS Price List API on 2026-12-05
# (the preflight read the same value for every region we use). vCPUs for the quota check.
ONDEMAND = {"g6e.8xlarge": 4.53, "g6e.16xlarge": 7.58, "g6e.12xlarge": 10.4926, "g6e.4xlarge": 3.00, "m7i.16xlarge": 3.2256}
VCPU = {"g6e.8xlarge": 32, "g6e.16xlarge": 64, "g6e.12xlarge": 48, "g6e.4xlarge": 16, "m7i.16xlarge": 64}
DISK_PER_H = 0.03


def aws(*a, region=None, check=True):
    cmd = ["aws"] + list(a) + ["--output", "json"]
    if region:
        cmd += ["--region", region]
    p = subprocess.run(cmd, capture_output=True, text=True)
    if p.returncode != 0:
        if check:
            raise RuntimeError(p.stderr.strip()[-600:])
        return None, p.stderr
    return (json.loads(p.stdout) if p.stdout.strip() else None), p.stderr


def load():
    try:
        return json.load(open(STATE))
    except OSError:
        return {}


def save(st):
    os.makedirs(FLEET, exist_ok=True)
    json.dump(st, open(STATE + ".tmp", "w"), indent=1); os.replace(STATE + ".tmp", STATE)


def log(ev, **kw):
    os.makedirs(FLEET, exist_ok=True)
    rec = {"t": time.time(), "utc": time.strftime("%FT%TZ", time.gmtime()), "event": ev, **kw}
    open(LEDGER, "a").write(json.dumps(rec) + "\n")
    print(f"{rec['utc']} {ev} " + " ".join(f"{k}={v}" for k, v in kw.items()), flush=True)


def spend(st, now=None):
    now = now or time.time(); total = 0.0; rows = []
    for n, v in st.items():
        end = v.get("ended") or now
        h = max(0.0, end - v["launched"]) / 3600
        c = h * (v["rate"] + DISK_PER_H)
        total += c; rows.append((n, v["type"], v["market"], v["rate"], h, c, "ended" if v.get("ended") else "running"))
    return total, rows


def ensure_sg_key(region, myip):
    vpc = aws("ec2", "describe-vpcs", "--filters", "Name=isDefault,Values=true", region=region)[0]["Vpcs"][0]["VpcId"]
    if not os.path.exists(KEYFILE):
        os.makedirs(os.path.dirname(KEYFILE), mode=0o700, exist_ok=True)
        aws("ec2", "delete-key-pair", "--key-name", KEYNAME, region=region, check=False)
        km = subprocess.run(["aws", "ec2", "create-key-pair", "--key-name", KEYNAME, "--query", "KeyMaterial", "--output", "text",
                             "--region", region, "--tag-specifications",
                             f"ResourceType=key-pair,Tags=[{{Key=Project,Value={TAG}}}]"], capture_output=True, text=True, check=True).stdout
        open(KEYFILE, "w").write(km); os.chmod(KEYFILE, 0o600)
    if aws("ec2", "describe-key-pairs", "--key-names", KEYNAME, region=region, check=False)[0] is None:
        pub = subprocess.run(["ssh-keygen", "-y", "-f", KEYFILE], capture_output=True, text=True, check=True).stdout
        with tempfile.NamedTemporaryFile("w", suffix=".pub") as f:
            f.write(pub); f.flush()
            aws("ec2", "import-key-pair", "--key-name", KEYNAME, "--public-key-material", "fileb://" + f.name, region=region)
    sgs = aws("ec2", "describe-security-groups", "--filters", f"Name=group-name,Values={KEYNAME}", f"Name=vpc-id,Values={vpc}", region=region)[0]["SecurityGroups"]
    if sgs:
        sg = sgs[0]["GroupId"]
    else:
        sg = aws("ec2", "create-security-group", "--group-name", KEYNAME, "--description", "ultimatum swarm ssh", "--vpc-id", vpc,
                 "--tag-specifications", f"ResourceType=security-group,Tags=[{{Key=Project,Value={TAG}}}]", region=region)[0]["GroupId"]
    aws("ec2", "revoke-security-group-ingress", "--group-id", sg, "--protocol", "tcp", "--port", "22", "--cidr", "0.0.0.0/0", region=region, check=False)
    aws("ec2", "authorize-security-group-ingress", "--group-id", sg, "--protocol", "tcp", "--port", "22", "--cidr", f"{myip}/32", region=region, check=False)
    return sg


def quota(region, code):
    r, _ = aws("service-quotas", "get-service-quota", "--service-code", "ec2", "--quota-code", code, region=region, check=False)
    return float(r["Quota"]["Value"]) if r else 0.0


def used_vcpu(region, spot):
    r, _ = aws("ec2", "describe-instances", "--filters", "Name=instance-state-name,Values=pending,running", region=region, check=False)
    n = 0
    for res in (r or {}).get("Reservations", []):
        for i in res["Instances"]:
            if (i.get("InstanceLifecycle") == "spot") == spot:
                n += i["CpuOptions"]["CoreCount"] * i["CpuOptions"]["ThreadsPerCore"]
    return n


def spot_prices(region, itype):
    r = aws("ec2", "describe-spot-price-history", "--instance-types", itype, "--product-descriptions", "Linux/UNIX",
            "--start-time", time.strftime("%FT%TZ", time.gmtime(time.time() - 1800)), region=region)[0]["SpotPriceHistory"]
    best = {}
    for x in r:
        if x["AvailabilityZone"] not in best or x["Timestamp"] > best[x["AvailabilityZone"]][1]:
            best[x["AvailabilityZone"]] = (float(x["SpotPrice"]), x["Timestamp"])
    return sorted((p, z) for z, (p, _) in best.items())


def ami(region):
    r = aws("ec2", "describe-images", "--owners", "amazon", "--filters",
            "Name=name,Values=Deep Learning Base OSS Nvidia Driver GPU AMI (Ubuntu 22.04)*", "Name=state,Values=available",
            "--query", "sort_by(Images,&CreationDate)[-1].ImageId", region=region)[0]
    return r


REAPER = r"""#!/bin/bash
# swarm-reaper: powers the VM off (shutdown means terminate) when its deadline passes or it has been idle too long.
# Active means any of: a mur process, 1-minute load above 0.3, GPU busy above 3%, network receive above 200 KB/s,
# or /run/swarm-keepalive touched in the last IDLE_MIN minutes (the driver touches it while it works).
DEADLINE=$(cat /etc/swarm-deadline); IDLE_MIN=$(cat /etc/swarm-idle-min); last=$(date +%s)
rx() { awk 'NR>2{gsub(":","",$1); if($1!="lo") s+=$2} END{print s+0}' /proc/net/dev; }
prev=$(rx); logger -t swarm-reaper "start deadline=$DEADLINE idle_min=$IDLE_MIN"
while sleep 20; do
  now=$(date +%s)
  if [ "$now" -ge "$DEADLINE" ]; then logger -t swarm-reaper "deadline reached"; systemctl poweroff; exit 0; fi
  cur=$(rx); rate=$(( (cur - prev) / 20 )); prev=$cur; act=0
  why=""
  pgrep -x mur >/dev/null && why="$why mur"
  awk '{exit !($1>0.3)}' /proc/loadavg && why="$why load=$(cut -d' ' -f1 /proc/loadavg)"
  [ "$rate" -gt 200000 ] && why="$why net=${rate}"
  command -v nvidia-smi >/dev/null && [ "$(nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits 2>/dev/null | head -1)" -gt 3 ] 2>/dev/null && why="$why gpu"
  [ -f /run/swarm-keepalive ] && [ $(( now - $(stat -c %Y /run/swarm-keepalive) )) -lt $(( IDLE_MIN * 60 )) ] && why="$why keepalive"
  [ -n "$why" ] && act=1; [ $(( now % 60 )) -lt 20 ] && logger -t swarm-reaper "active:${why:- none} idle_for=$(( now - last ))s"
  [ "$act" = 1 ] && last=$now
  if [ $(( now - last )) -ge $(( IDLE_MIN * 60 )) ]; then logger -t swarm-reaper "idle for ${IDLE_MIN} min"; systemctl poweroff; exit 0; fi
done
"""


def userdata(max_hours, idle_min):
    deadline = int(time.time() + max_hours * 3600)
    return ("#!/bin/bash\n"
            f"echo {deadline} > /etc/swarm-deadline\necho {int(round(idle_min))} > /etc/swarm-idle-min\n"
            "cat > /usr/local/bin/swarm-reaper <<'EOF_REAPER'\n" + REAPER + "EOF_REAPER\n"
            "chmod +x /usr/local/bin/swarm-reaper\n"
            "cat > /etc/systemd/system/swarm-reaper.service <<'EOF_UNIT'\n[Unit]\nDescription=swarm idle and deadline reaper\n"
            "[Service]\nExecStart=/usr/local/bin/swarm-reaper\nRestart=always\n[Install]\nWantedBy=multi-user.target\nEOF_UNIT\n"
            "systemctl daemon-reload && systemctl enable --now swarm-reaper\n"
            f"shutdown -h +{int(max_hours * 60) + 5} \"{TAG} second safety timer\"\n")


def run_instance(region, az, itype, sg, image, spot, max_hours, vol_gb, name, idle_min=20, sub=None):
    vpc_sub = aws("ec2", "describe-subnets", "--filters", f"Name=availability-zone,Values={az}", "Name=default-for-az,Values=true", region=region)[0]["Subnets"][0]["SubnetId"]
    ud = userdata(max_hours, idle_min)
    with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=False) as f:
        f.write(ud); udf = f.name
    tags = lambda t: f"ResourceType={t},Tags=[{{Key=Project,Value={TAG}}},{{Key=Name,Value={TAG}-{name}}}]"
    cmd = ["ec2", "run-instances", "--image-id", image, "--instance-type", itype, "--key-name", KEYNAME, "--security-group-ids", sg,
           "--subnet-id", vpc_sub, "--instance-initiated-shutdown-behavior", "terminate", "--user-data", "file://" + udf,
           "--block-device-mappings", f"DeviceName=/dev/sda1,Ebs={{VolumeSize={vol_gb},VolumeType=gp3,DeleteOnTermination=true}}",
           "--metadata-options", "HttpTokens=required", "--tag-specifications", tags("instance"), tags("volume")]
    if spot:
        cmd += ["--instance-market-options", "MarketType=spot,SpotOptions={SpotInstanceType=one-time,InstanceInterruptionBehavior=terminate}"]
    r, err = aws(*cmd, region=region, check=False)
    os.unlink(udf)
    return (r["Instances"][0]["InstanceId"], None) if r else (None, err.strip().splitlines()[-1] if err.strip() else "failed")


def cmd_up(a):
    st = load()
    if a.name in st and not st[a.name].get("ended"):
        sys.exit(f"{a.name} is already in the fleet")
    region, itype = a.region, a.type
    myip = urllib.request.urlopen("https://checkip.amazonaws.com", timeout=8).read().decode().strip()
    sg = ensure_sg_key(region, myip); image = ami(region)
    need = VCPU[itype]; od = ONDEMAND[itype]
    t0 = time.time(); iid = None; market = None; az_used = None; rate = None; spot_note = ""
    # 1. spot, for the whole window
    sq = quota(region, "L-3819A6DF")
    if sq - used_vcpu(region, True) < need:
        spot_note = f"spot vCPU quota {sq:.0f} with {used_vcpu(region, True)} in use cannot hold {need}"
        log("spot-impossible", name=a.name, why=spot_note)
    else:
        log("spot-hunt-start", name=a.name, type=itype, region=region, window_min=a.spot_window_min)
        while iid is None and time.time() - t0 < a.spot_window_min * 60:
            prices = spot_prices(region, itype)
            zones = [z for _, z in prices] if not a.az else [a.az]
            for p, z in [(p, z) for p, z in prices if z in zones]:
                iid, err = run_instance(region, z, itype, sg, image, True, a.max_hours, a.vol_gb, a.name)
                if iid:
                    market, az_used, rate = "spot", z, round(p * 1.25, 4); break
                log("spot-refused", name=a.name, az=z, why=err[-120:])
            if iid is None:
                time.sleep(60)
        if iid is None:
            spot_note = f"no spot capacity in {a.spot_window_min} min"
            log("spot-gave-up", name=a.name, why=spot_note)
    # 2. on-demand fallback for this VM
    if iid is None:
        t1 = time.time()
        while iid is None and time.time() - t1 < a.od_window_min * 60:
            zones = [z for _, z in spot_prices(region, itype)] if not a.az else [a.az]
            for z in zones:
                iid, err = run_instance(region, z, itype, sg, image, False, a.max_hours, a.vol_gb, a.name)
                if iid:
                    market, az_used, rate = "ondemand", z, od; break
                log("ondemand-refused", name=a.name, az=z, why=err[-120:])
            if iid is None:
                time.sleep(60)
        if iid is None:
            log("no-capacity", name=a.name); sys.exit(2)
    launched = time.time()
    st = load(); st[a.name] = {"id": iid, "type": itype, "region": region, "az": az_used, "market": market, "rate": rate,
                               "launched": launched, "max_hours": a.max_hours, "spot_note": spot_note, "ip": None}
    save(st)  # billed from here, so the ledger and the watchdog already know it
    log("launched", name=a.name, id=iid, type=itype, market=market, az=az_used, rate_usd_h=rate, waited_s=round(launched - t0))
    aws("ec2", "wait", "instance-running", "--instance-ids", iid, region=region)
    r = aws("ec2", "describe-instances", "--instance-ids", iid, region=region)[0]["Reservations"][0]["Instances"][0]
    st = load(); st[a.name]["ip"] = r.get("PublicIpAddress"); st[a.name]["private_ip"] = r.get("PrivateIpAddress"); save(st)
    log("running", name=a.name, ip=st[a.name]["ip"])
    print(json.dumps({"name": a.name, "ip": st[a.name]["ip"], "market": market, "id": iid}))


def terminate(st, names):
    for n in names:
        v = st[n]
        if v.get("ended"):
            continue
        r, err = aws("ec2", "terminate-instances", "--instance-ids", v["id"], region=v["region"], check=False)
        if r is None:  # the call failed (for example the login expired): the VM is NOT known to be gone
            log("TERMINATE-FAILED", name=n, id=v["id"], why=err.strip()[-120:]); continue
        v["ended"] = time.time()
        log("terminated", name=n, id=v["id"], hours=round((v["ended"] - v["launched"]) / 3600, 3))


def cmd_down(a):
    st = load()
    names = list(st) if a.all else a.names
    terminate(st, names); save(st)
    # also anything tagged that the state file does not know (a crashed `up`), in the regions in use
    for region in sorted({v["region"] for v in st.values()} | {"us-west-2"}):
        r, _ = aws("ec2", "describe-instances", "--filters", f"Name=tag:Project,Values={TAG}",
                   "Name=instance-state-name,Values=pending,running,stopping,stopped", region=region, check=False)
        known = {v["id"] for v in st.values() if not v.get("ended")}
        ids = [i["InstanceId"] for res in (r or {}).get("Reservations", []) for i in res["Instances"]]
        stray = [i for i in ids if i not in known] if not a.all else ids
        if stray:
            aws("ec2", "terminate-instances", "--instance-ids", *stray, region=region, check=False); log("terminated-stray", region=region, ids=",".join(stray))
    cmd_status(a)


def cmd_status(a):
    st = load(); total, rows = spend(st)
    for n, t, m, rate, h, c, state in rows:
        print(f"{n:10} {t:14} {m:9} ${rate:>6.2f}/h {h:5.2f} h ${c:6.2f} {state}")
    print(f"estimated spend so far: ${total:.2f}")


def cmd_watch(a):
    log("watch-start", ceiling=a.ceiling, warn=a.warn)
    warned = False
    while True:
        st = load(); total, _ = spend(st)
        if total >= a.ceiling:
            log("CEILING-REACHED", spend=round(total, 2)); terminate(st, list(st)); save(st)
            for region in {v["region"] for v in st.values()}:
                r, _ = aws("ec2", "describe-instances", "--filters", f"Name=tag:Project,Values={TAG}", "Name=instance-state-name,Values=pending,running", region=region, check=False)
                ids = [i["InstanceId"] for res in (r or {}).get("Reservations", []) for i in res["Instances"]]
                if ids:
                    aws("ec2", "terminate-instances", "--instance-ids", *ids, region=region, check=False)
            sys.exit(4)
        if total >= a.warn and not warned:
            log("WARN-80", spend=round(total, 2)); warned = True
        time.sleep(a.every)


def cmd_markended(a):
    """Record that a VM is gone (AWS reclaimed it), so its name can be started again and billing stops at now."""
    st = load()
    if a.name in st and not st[a.name].get("ended"):
        st[a.name]["ended"] = time.time(); save(st); log("marked-ended", name=a.name, id=st[a.name]["id"])


def cmd_selftest(a):
    """Launch two throwaway t3.micro VMs with the real reaper (one must die idle, one at its deadline) and wait for both to terminate."""
    region = "us-west-2"
    myip = urllib.request.urlopen("https://checkip.amazonaws.com", timeout=8).read().decode().strip()
    sg = ensure_sg_key(region, myip)
    image = aws("ssm", "get-parameter", "--name", "/aws/service/canonical/ubuntu/server/22.04/stable/current/amd64/hvm/ebs-gp2/ami-id",
                "--query", "Parameter.Value", region=region)[0]
    az = "us-west-2b"; ids = {}
    for mode, hours, idle in (("idle", 0.5, a.idle_min), ("deadline", a.idle_min / 60, 60)):
        iid, err = run_instance(region, az, "t3.micro", sg, image, False, hours, 8, "selftest-" + mode, idle_min=idle)
        if not iid:
            sys.exit(f"selftest {mode}: {err}")
        ids[mode] = iid; log("selftest-launched", mode=mode, id=iid)
    t0 = time.time(); done = {}
    while len(done) < 2 and time.time() - t0 < a.wait_min * 60:
        time.sleep(30)
        for mode, iid in ids.items():
            if mode in done:
                continue
            r = aws("ec2", "describe-instances", "--instance-ids", iid, region=region)[0]["Reservations"][0]["Instances"][0]
            if r["State"]["Name"] == "terminated":
                done[mode] = round((time.time() - t0) / 60, 1); log("selftest-terminated", mode=mode, id=iid, after_min=done[mode])
    for mode, iid in ids.items():
        if mode not in done:
            aws("ec2", "terminate-instances", "--instance-ids", iid, region=region, check=False); log("selftest-FAILED-to-self-terminate", mode=mode, id=iid)
    print("selftest result:", done or "none terminated by itself")
    sys.exit(0 if len(done) == 2 else 3)


def main():
    ap = argparse.ArgumentParser(); sp = ap.add_subparsers(dest="cmd", required=True)
    u = sp.add_parser("up"); u.add_argument("name"); u.add_argument("type", choices=sorted(ONDEMAND))
    u.add_argument("--region", default="us-west-2"); u.add_argument("--spot-window-min", type=float, default=60)
    u.add_argument("--od-window-min", type=float, default=40); u.add_argument("--max-hours", type=float, default=2)
    u.add_argument("--vol-gb", type=int, default=200); u.add_argument("--az", default="")
    t = sp.add_parser("selftest"); t.add_argument("--idle-min", type=float, default=3); t.add_argument("--wait-min", type=float, default=15)
    m = sp.add_parser("mark-ended"); m.add_argument("name")
    sp.add_parser("status"); sp.add_parser("cost")
    d = sp.add_parser("down"); d.add_argument("--all", action="store_true"); d.add_argument("names", nargs="*")
    w = sp.add_parser("watch"); w.add_argument("--ceiling", type=float, default=100); w.add_argument("--warn", type=float, default=80)
    w.add_argument("--every", type=float, default=60)
    a = ap.parse_args()
    {"up": cmd_up, "status": cmd_status, "cost": cmd_status, "down": cmd_down, "watch": cmd_watch, "selftest": cmd_selftest, "mark-ended": cmd_markended}[a.cmd](a)


if __name__ == "__main__":
    main()
