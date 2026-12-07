#!/usr/bin/env bash
# Read-only check of what a run needs. Starts nothing, creates nothing, costs nothing.
# Use:  scripts/preflight.sh [local|aws|host]
#   local  this machine: mur, python3, the dataset (enough for tests/smoke.sh and the stub launch burst)
#   aws    local, plus what infra/run.sh needs: aws CLI v2, a login, GPU quota, ssh, rsync, Hugging Face access to Llama,
#          and per machine the live spot and on-demand prices, a time range and a cost range, then the cheapest and the
#          fastest option. Env: REGIONS ("us-east-1 us-east-2 us-west-2")  CHOICES (type:vCPUs; default: every one-L40S
#          g6e size)  SPOT_ONLY (1: count spot only)  MAX_RUN_HOURS (2: for the worst case)
#   host   local, plus what infra/run_on_host.sh needs from your own GPU machine. Env: HOST (user@address)  SSH_KEY
#          HOSTS ("user@a user@b ..."): check several machines and estimate one multi-host run over them
# Multi-host estimates (START_HERE.md, "Multi-host"): aws also prices HOSTS_N (4) machines of each size, or as many as the
# quota of one region allows, as one spot VM plus on-demand VMs (all spot with SPOT_ONLY=1).
# Prints one line per check (ok, FIX or info) and ends with READY or NOT READY. Exit code 0 means ready.
# It checks everything that can be checked, so nobody has to be asked: the OS, the Hugging Face token and its access to
# Llama, AWS profiles, login, quota, spot and on-demand prices, and a rough time and cost estimate per machine choice.
set -uo pipefail
export LC_ALL=C   # decimal points in printf and awk, whatever the user's locale
cd "$(dirname "$0")/.."
TARGET="${1:-local}"
case "$TARGET" in local|aws|host) ;; *) echo "use: scripts/preflight.sh [local|aws|host]"; exit 2;; esac
MIN_MUR=0.14.0; MIN_GPU_MIB=44000; MIN_DISK_GB=100
FIXES=0
ok()   { printf '  ok    %s\n' "$*"; }
fix()  { printf '  FIX   %s\n' "$1"; shift; for l in "$@"; do printf '        %s\n' "$l"; done; FIXES=$((FIXES + 1)); }
info() { printf '  info  %s\n' "$*"; }
has()  { command -v "$1" >/dev/null 2>&1; }
# version_ge A B: true when version A is B or later (numeric, dot separated)
version_ge() { awk -v a="$1" -v b="$2" 'BEGIN { n = split(a, x, "."); split(b, y, ".")
  for (i = 1; i <= 3; i++) { if (x[i] + 0 > y[i] + 0) exit 0; if (x[i] + 0 < y[i] + 0) exit 1 } exit 0 }'; }
# Time model, used by the aws and host checks (python3, so it reads the same everywhere). For V vCPUs:
#   low  = 0.35 h (VM boot, installing vLLM, downloading both models, starting the servers, the slice stage, pulling the
#          results; about 20 minutes on the reference run, 25 minutes in all) + three waves of 12,348 capsules. Launching is CPU-bound: the reference run did about 240 capsules/s on 64 vCPUs, of which about 2
#          serve the models, so the rate is 240 x (V - 2) / 62. Wave B is model-bound at about 135/s on one L40S.
#   high = 1.5 x low: slower downloads, launch rates that do not scale down evenly, a retried stage.
# With n hosts each runs 1/n of every wave while the setup stays the same, so the waves shrink about n times, the total does not.
HOURS_PY='def waves(v, n=1):
    cpu = 240.0 * max(v - 2, 1) / 62
    return (12348 / cpu + 12348 / min(cpu, 135.0) + 12348 / cpu) / n
def hours(v, n=1):
    low = 0.35 + waves(v, n) / 3600
    return low, 1.5 * low'
hours() { python3 -I -c "$HOURS_PY
lo, hi = hours(int(\"$1\")); print(\"%.1f to %.1f\" % (lo, hi))"; }
INSTALL_MUR="curl -fsSL https://install.murmur.rs | sh"

echo "preflight: $TARGET"
echo "this machine"
if has mur; then
  v="$(mur version 2>/dev/null | awk 'NR==1{print $2}' | sed 's/-.*//')"
  if version_ge "$v" "$MIN_MUR"; then ok "mur $v (needs $MIN_MUR or later)"
  else fix "mur $v is older than $MIN_MUR" "update to the latest release: $INSTALL_MUR"; fi
else
  fix "mur is not installed" "install the latest release (macOS, Linux x86_64): $INSTALL_MUR"
fi
if has python3; then
  pv="$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
  if version_ge "$pv" 3.9; then ok "python3 $pv"; else fix "python3 $pv is older than 3.9"; fi
else fix "python3 is not installed (3.9 or later)"; fi
has curl && ok "curl" || fix "curl is not installed"
OS="$(uname -s)"
if [ "$OS" = Linux ]; then ok "Linux: capsules can run here"
else
  info "this machine is $OS: capsules cannot run here (sealed containment needs a Linux mount namespace), so skip"
  info "tests/smoke.sh and the stub burst here; the real run checks the whole path on the Linux GPU machine first (slice stage)"
fi
if [ -s data/wave1_3_response.csv ] && [ -s data/wave1_3_response_label.csv ]; then ok "Twin-2K-500 files in ./data"
else fix "the dataset is not downloaded" "run scripts/fetch_data.sh"; fi

if [ "$TARGET" != local ]; then
  for t in ssh rsync; do has "$t" && ok "$t" || fix "$t is not installed"; done
  TOK="${HF_TOKEN:-}"; [ -z "$TOK" ] && [ -s ~/.cache/huggingface/token ] && TOK="$(cat ~/.cache/huggingface/token)"
  LLAMA=https://huggingface.co/meta-llama/Llama-3.1-8B-Instruct
  if [ -z "$TOK" ]; then
    fix "no Hugging Face token (HF_TOKEN is empty and ~/.cache/huggingface/token is missing)" \
        "1. accept the Llama licence with the account that will own the token: $LLAMA" \
        "2. create a Read token (fine-grained: read access to public gated repos, nothing else): https://huggingface.co/settings/tokens" \
        "3. make it visible to the agent: the harness's secret setting for HF_TOKEN if it has one; else export HF_TOKEN in ~/.zshrc or ~/.bashrc and" \
        "   restart the agent from a new terminal; else write ~/.cache/huggingface/token (huggingface-cli login or hf auth login, if the CLI is installed)"
  else
    code="$(printf 'Authorization: Bearer %s\n' "$TOK" | curl -s -m 20 -o /dev/null -w '%{http_code}' -H @- \
      $LLAMA/resolve/main/config.json)"
    case "$code" in
      200) ok "Hugging Face token has access to meta-llama/Llama-3.1-8B-Instruct" ;;
      401) fix "the Hugging Face token was refused" "check HF_TOKEN, or create a new Read token: https://huggingface.co/settings/tokens" ;;
      403) fix "the token's account has no access yet to the gated meta-llama/Llama-3.1-8B-Instruct" \
               "accept the licence at $LLAMA with the account that owns the token; approval can take a while" \
               "a fine-grained token also needs read access to public gated repos" ;;
      *)   fix "could not check Hugging Face access (HTTP $code)" "check the network and run this again" ;;
    esac
    code="$(printf 'Authorization: Bearer %s\n' "$TOK" | curl -sL -m 20 -o /dev/null -w '%{http_code}' -H @- \
      https://huggingface.co/marcelbinz/Llama-3.1-Minitaur-8B/resolve/main/config.json)"
    [ "$code" = 200 ] && ok "marcelbinz/Llama-3.1-Minitaur-8B is reachable" \
      || fix "marcelbinz/Llama-3.1-Minitaur-8B is not reachable (HTTP $code)" "check the network and the token, and run this again"
  fi
fi

if [ "$TARGET" = aws ]; then
  echo "AWS"
  REGIONS="${REGIONS:-us-east-1 us-east-2 us-west-2}"
  CHOICES="${CHOICES:-g6e.xlarge:4 g6e.2xlarge:8 g6e.4xlarge:16 g6e.8xlarge:32 g6e.16xlarge:64}"   # every one-L40S size
  if ! has aws; then
    fix "aws CLI is not installed" "install AWS CLI v2: https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
  elif ! aws --version 2>&1 | grep -q '^aws-cli/2'; then
    fix "aws CLI is not version 2 ($(aws --version 2>&1 | awk '{print $1}'))" "install AWS CLI v2"
  elif ! who="$(aws sts get-caller-identity --query Arn --output text 2>/dev/null)"; then
    profiles="$(aws configure list-profiles 2>/dev/null | tr '\n' ' ')"
    if [ -z "$profiles" ]; then
      fix "aws CLI has no profile configured" \
          "IAM Identity Center (SSO): aws configure sso     access keys: aws configure     then set AWS_PROFILE; permissions: iam/policy.json"
    else
      fix "aws CLI is not logged in (AWS_PROFILE=${AWS_PROFILE:-unset}; profiles: ${profiles% })" \
          "SSO profile: aws sso login --profile <name>     access keys: check them with aws configure     then set AWS_PROFILE" \
          "if aws sso login says the profile has no SSO settings, run aws configure sso instead; permissions: iam/policy.json"
    fi
  else
    ok "aws CLI v2, logged in as $who"
    # Raw facts for the comparison below, one per line: Q region spot-quota od-quota | S type region price zone | O type region price
    DATA=""
    for REGION in $REGIONS; do
      qs="$(aws service-quotas get-service-quota --service-code ec2 --quota-code L-3819A6DF --region "$REGION" --query Quota.Value --output text 2>/dev/null)"
      qo="$(aws service-quotas get-service-quota --service-code ec2 --quota-code L-DB2E81BA --region "$REGION" --query Quota.Value --output text 2>/dev/null)"
      info "$REGION: G and VT quota spot ${qs:-?} vCPU, on-demand ${qo:-?} vCPU"
      DATA="$DATA
Q $REGION ${qs:-0} ${qo:-0}"
    done
    for CHOICE in $CHOICES; do
      ITYPE=${CHOICE%%:*}; DATA="$DATA
C $ITYPE ${CHOICE##*:}"
      for REGION in $REGIONS; do
        sp="$(aws ec2 describe-spot-price-history --region "$REGION" --instance-types "$ITYPE" --product-descriptions Linux/UNIX \
          --start-time "$(date -u +%FT%TZ)" --query 'SpotPriceHistory[].[SpotPrice,AvailabilityZone]' --output text 2>/dev/null | sort -n | head -1)"
        [ -n "$sp" ] && DATA="$DATA
S $ITYPE $REGION $sp"
        case "$REGION" in
          us-east-1) LOC="US East (N. Virginia)";; us-east-2) LOC="US East (Ohio)";; us-west-1) LOC="US West (N. California)";;
          us-west-2) LOC="US West (Oregon)";; ca-central-1) LOC="Canada (Central)";; eu-west-1) LOC="EU (Ireland)";;
          eu-west-2) LOC="EU (London)";; eu-central-1) LOC="EU (Frankfurt)";; eu-north-1) LOC="EU (Stockholm)";;
          ap-northeast-1) LOC="Asia Pacific (Tokyo)";; ap-south-1) LOC="Asia Pacific (Mumbai)";; ap-southeast-2) LOC="Asia Pacific (Sydney)";;
          *) LOC="";;
        esac
        [ -n "$LOC" ] || continue
        od="$(aws pricing get-products --region us-east-1 --service-code AmazonEC2 --max-items 1 --filters \
          Type=TERM_MATCH,Field=instanceType,Value="$ITYPE" Type=TERM_MATCH,Field=location,Value="$LOC" \
          Type=TERM_MATCH,Field=operatingSystem,Value=Linux Type=TERM_MATCH,Field=tenancy,Value=Shared \
          Type=TERM_MATCH,Field=preInstalledSw,Value=NA Type=TERM_MATCH,Field=capacitystatus,Value=Used \
          "Type=TERM_MATCH,Field=licenseModel,Value=No License required" \
          --query 'PriceList[0]' --output text 2>/dev/null | python3 -I -c 'import sys, json
try:
    d = json.loads(sys.stdin.read()); print(next(float(p["pricePerUnit"]["USD"]) for o in d["terms"]["OnDemand"].values() for p in o["priceDimensions"].values()))
except Exception:
    pass')"
        [ -n "$od" ] && DATA="$DATA
O $ITYPE $REGION $od"
      done
    done
    # Per machine: time range, prices per region with quota, cost range; then the cheapest and the fastest. Last line: ELIGIBLE=0|1
    report="$(printf '%s\n' "$DATA" | python3 -I -c "$HOURS_PY
import sys
spot_only = sys.argv[1] == '1'; max_h = float(sys.argv[2]); stamp = sys.argv[3]; want_n = int(sys.argv[4])
Q, S, O, C = {}, {}, {}, []
for line in sys.stdin:
    f = line.split()
    if not f: continue
    if f[0] == 'Q': Q[f[1]] = (float(f[2]), float(f[3]))
    elif f[0] == 'C': C.append((f[1], int(f[2])))
    elif f[0] == 'S': S[(f[1], f[2])] = (float(f[3]), f[4])
    elif f[0] == 'O': O[(f[1], f[2])] = (float(f[3]), '')
usd = lambda x: '\$%.2f' % x
out, options, multi, eligible = [], [], [], False
for it, need in C:
    lo, hi = hours(need)
    out.append('%s (%d vCPU), single host: about %.1f to %.1f h, of which the three waves about %.0f s' % (it, need, lo, hi, waves(need)))
    markets = [('spot', 0, S)] + ([] if spot_only else [('on demand', 1, O)])
    worst = []
    for name, qi, table in markets:
        regions = [r for r in Q if Q[r][qi] >= need]
        if not regions:
            out.append('  %s: no region has %d vCPU of %s quota' % (name, need, name)); continue
        eligible = True
        prices = [(r, table[(it, r)]) for r in regions if (it, r) in table]
        if not prices:
            out.append('  %s: quota in %s, but no price could be read; look it up' % (name, ' '.join(regions))); continue
        ps = [p for _, (p, _z) in prices]
        where = ', '.join('%s %s/h%s' % (r, usd(p), ' (%s)' % z if z else '') for r, (p, z) in prices)
        out.append('  %s now: %s; cost about %s to %s' % (name, where, usd(min(ps) * lo), usd(max(ps) * hi)))
        worst.append(max(ps))
        options.append((min(ps) * lo, it, need, name, min(ps), prices[ps.index(min(ps))][0], lo, hi))
    if worst:
        out.append('  worst case at MAX_RUN_HOURS=%g: %s' % (max_h, usd(max(worst) * max_h)) +
                   ('' if hi <= max_h else '; the high estimate is longer than that, so set a longer limit'))
    # multi-host: the most hosts (up to want_n) that one region's quota holds: one spot VM and the rest on demand
    best = None
    for n in range(want_n, 1, -1):
        for r in Q:
            qs, qo = Q[r]
            if spot_only:
                n_spot = n
            else:
                n_spot = 1 if qs >= need and qo >= need * (n - 1) and (it, r) in S else 0
            n_od = n - n_spot
            if qs < need * n_spot or qo < need * n_od: continue
            if (n_spot and (it, r) not in S) or (n_od and (it, r) not in O): continue
            rate = (S[(it, r)][0] * n_spot if n_spot else 0) + (O[(it, r)][0] * n_od if n_od else 0)
            if best is None or rate < best[0]: best = (rate, n, r, n_spot, n_od)
        if best: break
    if best:
        rate, n, r, n_spot, n_od = best
        mlo, mhi = hours(need, n)
        out.append('  multi-host, %d x in %s (%d spot + %d on demand): about %.1f to %.1f h, waves about %.0f s; %s/h in all, cost about %s to %s, worst case %s'
                   % (n, r, n_spot, n_od, mlo, mhi, waves(need, n), usd(rate), usd(rate * mlo), usd(rate * mhi), usd(rate * max_h)))
        multi.append((waves(need, n), rate * mlo, it, n, r, n_spot, n_od, mhi, rate))
    else:
        out.append('  multi-host: not possible, no region has quota and prices for 2 of these')
def show(label, o):
    _, it, need, market, price, region, lo, hi = o
    others = ' '.join(r for r in Q if r != region)
    out.append('%s %s, %s, in %s, %s/h, about %.1f to %.1f h, about %s to %s' % (label, it, market, region, usd(price), lo, hi, usd(price * lo), usd(price * hi)))
    out.append('          settings: CHOICES=\"%s:%d\" REGIONS=\"%s\"%s' % (it, need, (region + ' ' + others).strip(), ' SPOT_ONLY=1' if market == 'spot' and not spot_only else ''))
if options:
    show('cheapest:', min(options))
    od = [o for o in options if o[3] == 'on demand']
    if od and min(options)[3] != 'on demand': show('cheapest on demand:', min(od))
    show('fastest: ', min(options, key=lambda o: (o[6], o[0])))
    if multi:
        w, c, it, n, r, n_spot, n_od, mhi, rate = min(multi)
        out.append('fastest multi-host: %d x %s in %s (%d spot + %d on demand), waves about %.0f s, about %s to %s (START_HERE.md, \"Multi-host\")'
                   % (n, it, r, n_spot, n_od, w, usd(c), usd(rate * mhi)))
    out.append('prices read %s: spot from describe-spot-price-history (cheapest zone; the run tries zones cheapest first),' % stamp)
    out.append('on demand from the AWS Price List API (Linux, shared tenancy); a run started later can pay a different price')
for l in out: print(l)
print('ELIGIBLE=%d' % eligible)
" "${SPOT_ONLY:-0}" "${MAX_RUN_HOURS:-2}" "$(date -u +%FT%TZ)" "${HOSTS_N:-4}")"
    printf '%s\n' "$report" | grep -v '^ELIGIBLE=' | while IFS= read -r l; do info "$l"; done
    case "$report" in *ELIGIBLE=1) ;; *)
      fix "no region has enough GPU quota for any of [$CHOICES]$([ "${SPOT_ONLY:-0}" = 1 ] && echo ' on spot (SPOT_ONLY=1)')" \
        "request vCPUs in Service Quotas: \"All G and VT Spot Instance Requests\" and/or \"Running On-Demand G and VT instances\"; new accounts start at 0, approval can take hours or days" ;;
    esac
    [ -f infra/state.json ] && info "infra/state.json exists: a VM from an earlier run may still be up (infra/down.sh removes it)"
  fi
fi

if [ "$TARGET" = host ] && [ -n "${HOSTS:-}" ]; then
  # every machine goes through the single-host check below; then the estimate for one run split over all of them
  n=0; minv=""
  for h in $HOSTS; do
    out="$(HOSTS= HOST="$h" "$0" host)" || FIXES=$((FIXES + 1))
    printf '%s\n' "$out" | sed -n '/^GPU machine/,$p' | grep -vE '^(READY|NOT READY)'
    v="$(printf '%s\n' "$out" | awk '$1 == "info" && $3 == "vCPUs:" {print $2; exit}')"
    n=$((n + 1)); [ -n "$v" ] && { [ -z "$minv" ] || [ "$v" -lt "$minv" ]; } && minv="$v"
  done
  if [ "$n" -ge 2 ] && [ -n "$minv" ]; then
    echo "single host or multi-host (equal shares, so the smallest machine, $minv vCPUs, sets the pace)"
    python3 -I -c "$HOURS_PY
import sys
v, n = int(sys.argv[1]), int(sys.argv[2])
for label, k in (('single host', 1), ('multi-host, %d machines' % n, n)):
    lo, hi = hours(v, k)
    print('  info  %s: about %.1f to %.1f h, of which the three waves about %.0f s' % (label, lo, hi, waves(v, k)))" "$minv" "$n"
  fi
elif [ "$TARGET" = host ]; then
  echo "GPU machine ${HOST:-}"
  if [ -z "${HOST:-}" ]; then
    fix "HOST is not set" "set HOST=user@address of a Linux GPU machine you can reach with ssh"
  else
    SSHO=(-o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new); [ -n "${SSH_KEY:-}" ] && SSHO+=(-i "$SSH_KEY")
    if ! ssh "${SSHO[@]}" "$HOST" true 2>/dev/null; then
      fix "cannot ssh to $HOST without a password prompt" "check HOST, SSH_KEY and that the machine is up"
    else
      ok "ssh to $HOST"
      # One round trip: key=value lines about the machine.
      facts="$(ssh "${SSHO[@]}" "$HOST" 'echo arch=$(uname -m)
        echo glibc=$(ldd --version 2>&1 | head -1 | awk "{print \$NF}")
        echo systemd=$(command -v systemctl >/dev/null && echo yes || echo no)
        echo sudo=$(sudo -n true 2>/dev/null && echo yes || echo no)
        echo venv=$(python3 -m venv --help >/dev/null 2>&1 && echo yes || echo no)
        echo curl=$(command -v curl >/dev/null && echo yes || echo no)
        echo gpu=$(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader,nounits 2>/dev/null | head -1 | tr " " "_")
        echo vcpu=$(nproc 2>/dev/null)
        echo disk_gb=$(df -Pk ~ | awk "NR==2{print int(\$4/1048576)}")' 2>/dev/null)"
      get() { echo "$facts" | sed -n "s/^$1=//p"; }
      [ "$(get arch)" = x86_64 ] && ok "x86_64" || fix "the machine is $(get arch), not x86_64 (mur publishes Linux x86_64 binaries)"
      g="$(get glibc)"; version_ge "${g:-0}" 2.34 && ok "glibc $g" || fix "glibc ${g:-unknown} is older than 2.34" "use Ubuntu 22.04 or later, Debian 12 or later, or RHEL 9 or later"
      [ "$(get systemd)" = yes ] && ok "systemd" || fix "systemd is missing (the launch runs in a systemd unit)"
      [ "$(get sudo)" = yes ] && ok "passwordless sudo" || fix "sudo asks for a password" "the scripts need sudo without a prompt (systemd unit, cgroup delegation)"
      [ "$(get venv)" = yes ] && ok "python3 with venv" || fix "python3 venv is missing" "for example: sudo apt-get install python3-venv"
      [ "$(get curl)" = yes ] && ok "curl" || fix "curl is missing on the machine"
      gpu="$(get gpu | tr '_' ' ')"
      if [ -z "$gpu" ]; then fix "no NVIDIA GPU found (nvidia-smi)" "install the NVIDIA driver, or pick a machine with a GPU"
      else
        mib="$(echo "$gpu" | awk -F', *' '{print $2+0}')"
        if [ "$mib" -ge "$MIN_GPU_MIB" ]; then ok "GPU $gpu MiB: room for both models at once"
        else fix "GPU $gpu MiB: both models at once need about 45 GB" "see START_HERE.md: serve one model at a time, or pick a larger GPU"; fi
      fi
      info "$(get vcpu) vCPUs: the launch rate grows with vCPUs (the reference run: about 240 capsules/s on 64)"
      [ -n "$(get vcpu)" ] && info "rough time on $(get vcpu) vCPUs: about $(hours "$(get vcpu)") h (setup, then the waves; see the time model in this script)"
      d="$(get disk_gb)"; [ "${d:-0}" -ge "$MIN_DISK_GB" ] && ok "$d GB free in the home folder" || fix "${d:-?} GB free in the home folder, needs about $MIN_DISK_GB GB"
      info "run_on_host.sh installs mur in ~/bin, vLLM in ~/venv, the models in ~/.cache/huggingface, and a systemd drop-in that"
      info "delegates cgroup controllers to user sessions; it restarts this user's systemd manager, which stops their user services"
    fi
  fi
fi

if [ "$FIXES" = 0 ]; then echo "READY"; exit 0; else echo "NOT READY: $FIXES to fix"; exit 1; fi
