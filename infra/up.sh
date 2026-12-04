#!/usr/bin/env bash
# Bring up one GPU VM (default g6e.16xlarge, spot) for the swarm run. Safe to rerun.
# Use:  infra/up.sh [--dry-run]     env: REGION (us-east-1) AZ (auto) ITYPE MARKET (spot|ondemand) MAX_HOURS (6) VOL_GB (200)
# AWS credentials come from your environment (AWS_PROFILE or the usual AWS_* variables). Everything it creates is
# tagged Project=$PROJECT_TAG, and the VM shuts itself down (and terminates) after MAX_HOURS.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REGION="${REGION:-us-east-1}"; MAX_HOURS="${MAX_HOURS:-6}"; VOL_GB="${VOL_GB:-200}"
ITYPE="${ITYPE:-g6e.16xlarge}"; TAG="${PROJECT_TAG:-ultimatum-swarm}"; NAME="$TAG-key"
DRY=""; [ "${1:-}" = "--dry-run" ] && DRY="--dry-run"
# Spot by default. MARKET=ondemand starts an on-demand instance instead.
MARKET_OPTS="--instance-market-options MarketType=spot,SpotOptions={SpotInstanceType=one-time,InstanceInterruptionBehavior=terminate}"
[ "${MARKET:-spot}" = ondemand ] && MARKET_OPTS=""
export AWS_DEFAULT_REGION="$REGION"
STATE="$HERE/state.json"; KEYDIR="$HERE/.keys"; mkdir -p "$KEYDIR"; chmod 700 "$KEYDIR"
tags() { echo "ResourceType=$1,Tags=[{Key=Project,Value=$TAG},{Key=Name,Value=$TAG}]"; }

# Reuse a live instance instead of starting a second one.
LIVE=$(aws ec2 describe-instances --filters "Name=tag:Project,Values=$TAG" \
  "Name=instance-state-name,Values=pending,running" --query 'Reservations[].Instances[].InstanceId' --output text)
if [ -n "$LIVE" ]; then echo "already running: $LIVE (run infra/down.sh first for a fresh one)"; exit 0; fi

MYIP=$(curl -s -m 8 https://checkip.amazonaws.com)
VPC=$(aws ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text)

# Key pair, private half stays in infra/.keys (gitignored).
if [ ! -f "$KEYDIR/$NAME.pem" ]; then
  aws ec2 delete-key-pair --key-name "$NAME" >/dev/null 2>&1 || true
  aws ec2 create-key-pair --key-name "$NAME" --tag-specifications "$(tags key-pair)" \
    --query KeyMaterial --output text > "$KEYDIR/$NAME.pem"; chmod 600 "$KEYDIR/$NAME.pem"
fi

# Key pairs are per region. Import the public half of the local key where it is missing.
if ! aws ec2 describe-key-pairs --key-names "$NAME" >/dev/null 2>&1; then
  PUB=$(mktemp); ssh-keygen -y -f "$KEYDIR/$NAME.pem" > "$PUB"
  aws ec2 import-key-pair --key-name "$NAME" --public-key-material "fileb://$PUB" --tag-specifications "$(tags key-pair)" >/dev/null
  rm -f "$PUB"
fi

# Security group: SSH from this host only.
SG=$(aws ec2 describe-security-groups --filters "Name=group-name,Values=$NAME" "Name=vpc-id,Values=$VPC" \
  --query 'SecurityGroups[0].GroupId' --output text)
if [ "$SG" = "None" ]; then
  SG=$(aws ec2 create-security-group --group-name "$NAME" --description "ultimatum swarm ssh" --vpc-id "$VPC" \
    --tag-specifications "$(tags security-group)" --query GroupId --output text)
fi
aws ec2 revoke-security-group-ingress --group-id "$SG" --protocol tcp --port 22 --cidr 0.0.0.0/0 >/dev/null 2>&1 || true
aws ec2 authorize-security-group-ingress --group-id "$SG" --protocol tcp --port 22 --cidr "$MYIP/32" >/dev/null 2>&1 || true

# Newest Deep Learning Base AMI (Ubuntu 22.04, NVIDIA driver) unless AMI_OWNER/AMI_NAME say otherwise.
AMI_OWNER="${AMI_OWNER:-amazon}"; AMI_NAME="${AMI_NAME:-Deep Learning Base OSS Nvidia Driver GPU AMI (Ubuntu 22.04)*}"
AMI=$(aws ec2 describe-images --owners "$AMI_OWNER" --filters \
  "Name=name,Values=$AMI_NAME" "Name=state,Values=available" \
  --query 'sort_by(Images,&CreationDate)[-1].ImageId' --output text)

# Cheapest zone by current spot price, unless AZ is set.
if [ -z "${AZ:-}" ]; then
  AZ=$(aws ec2 describe-spot-price-history --instance-types "$ITYPE" --product-descriptions Linux/UNIX \
    --start-time "$(date -u +%FT%TZ)" --query 'sort_by(SpotPriceHistory,&SpotPrice)[0].AvailabilityZone' --output text)
fi
SUBNET=$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC" "Name=availability-zone,Values=$AZ" \
  --query 'Subnets[0].SubnetId' --output text)

# Safety net: the VM powers off after MAX_HOURS, and shutdown means terminate.
UD=$(mktemp); trap 'rm -f "$UD"' EXIT
printf '#!/bin/bash\nshutdown -h +%d "ultimatum-swarm safety timer"\n' $((MAX_HOURS*60)) > "$UD"

echo "region=$REGION az=$AZ ami=$AMI sg=$SG ip=$MYIP max_hours=$MAX_HOURS"
set +e
OUT=$(aws ec2 run-instances $DRY --image-id "$AMI" --instance-type "$ITYPE" --key-name "$NAME" \
  --security-group-ids "$SG" --subnet-id "$SUBNET" \
  $MARKET_OPTS \
  --instance-initiated-shutdown-behavior terminate --user-data "file://$UD" \
  --block-device-mappings "DeviceName=/dev/sda1,Ebs={VolumeSize=$VOL_GB,VolumeType=gp3,DeleteOnTermination=true}" \
  --metadata-options HttpTokens=required \
  --tag-specifications "$(tags instance)" "$(tags volume)" --query 'Instances[0].InstanceId' --output text 2>&1)
RC=$?; set -e
if [ -n "$DRY" ]; then echo "$OUT" | tail -2; exit 0; fi
if [ $RC -ne 0 ]; then echo "run-instances failed: $OUT" >&2; exit 1; fi
IID="$OUT"; echo "instance $IID, waiting for running"
aws ec2 wait instance-running --instance-ids "$IID"
IP=$(aws ec2 describe-instances --instance-ids "$IID" --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
printf '{"instance":"%s","region":"%s","az":"%s","ip":"%s","launched":"%s"}\n' "$IID" "$REGION" "$AZ" "$IP" "$(date -u +%FT%TZ)" > "$STATE"
echo "up: ssh -i infra/.keys/$NAME.pem ubuntu@$IP   (state in infra/state.json)"
