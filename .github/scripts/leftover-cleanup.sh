#!/usr/bin/env bash
# Delete leftover e2e-ast-<digits> clusters and their nodes.
set -euo pipefail

leftover_clusters() {
  aws eks list-clusters --query 'clusters' --output text | tr '\t' '\n' | awk '/^e2e-ast-[0-9]+$/'
}

for cluster in $(leftover_clusters); do
  echo "Cleaning leftover cluster $cluster"
  instance_ids=$(aws ec2 describe-instances \
    --filters "Name=tag:kubernetes.io/cluster/${cluster},Values=owned" \
              "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].InstanceId' --output text)
  if [ -n "$instance_ids" ] && [ "$instance_ids" != "None" ]; then
    aws ec2 terminate-instances --instance-ids $instance_ids >/dev/null
  fi
  profiles=$(aws eks list-fargate-profiles --cluster-name "$cluster" --query 'fargateProfileNames' --output text || true)
  for profile in $profiles; do
    if [ -n "$profile" ] && [ "$profile" != "None" ]; then
      aws eks delete-fargate-profile --cluster-name "$cluster" --fargate-profile-name "$profile" || true
    fi
  done
  status=$(aws eks describe-cluster --name "$cluster" --query 'cluster.status' --output text 2>/dev/null || echo GONE)
  if [ "$status" != "DELETING" ] && [ "$status" != "GONE" ]; then
    aws eks delete-cluster --name "$cluster"
  fi
  aws eks wait cluster-deleted --name "$cluster"
  echo "Cluster $cluster is gone"
done

remaining=$(leftover_clusters || true)
if [ -n "$remaining" ]; then
  echo "e2e-ast clusters still present:"
  echo "$remaining"
  exit 1
fi
echo "No leftover e2e-ast clusters remain"
