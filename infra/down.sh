#!/usr/bin/env bash
# Terminate everything tagged Project=$PROJECT_TAG in REGIONS (default us-east-1 us-east-2 us-west-2). Safe to rerun.
# Use:  infra/down.sh [--keep-key]      AWS credentials come from your environment.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; TAG="${PROJECT_TAG:-ultimatum-swarm}"; NAME="$TAG-key"
for R in ${REGIONS:-us-east-1 us-east-2 us-west-2}; do
  export AWS_DEFAULT_REGION="$R"
  IDS=$(aws ec2 describe-instances --filters "Name=tag:Project,Values=$TAG" \
    "Name=instance-state-name,Values=pending,running,stopping,stopped" --query 'Reservations[].Instances[].InstanceId' --output text)
  if [ -n "$IDS" ]; then echo "$R: terminating $IDS"; aws ec2 terminate-instances --instance-ids $IDS >/dev/null; aws ec2 wait instance-terminated --instance-ids $IDS; fi
  for SG in $(aws ec2 describe-security-groups --filters "Name=tag:Project,Values=$TAG" --query 'SecurityGroups[].GroupId' --output text); do
    aws ec2 delete-security-group --group-id "$SG" >/dev/null 2>&1 && echo "$R: deleted $SG"
  done
  # Open spot requests left behind, if any.
  SIR=$(aws ec2 describe-spot-instance-requests --filters "Name=state,Values=open,active" --query 'SpotInstanceRequests[].SpotInstanceRequestId' --output text)
  [ -n "$SIR" ] && aws ec2 cancel-spot-instance-requests --spot-instance-request-ids $SIR >/dev/null && echo "$R: cancelled $SIR"
done
if [ "${1:-}" != "--keep-key" ]; then
  AWS_DEFAULT_REGION=us-east-1 aws ec2 delete-key-pair --key-name "$NAME" >/dev/null 2>&1; rm -f "$HERE/.keys/$NAME.pem"
fi
rm -f "$HERE/state.json"
echo "left running with tag $TAG:"
for R in ${REGIONS:-us-east-1 us-east-2 us-west-2}; do
  aws ec2 describe-instances --region "$R" --filters "Name=tag:Project,Values=$TAG" "Name=instance-state-name,Values=pending,running,stopping" --query 'Reservations[].Instances[].InstanceId' --output text
done | grep . || echo "none"
