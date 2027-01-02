#!/usr/bin/env bash
# Delete leftover e2e-ast-<digits> clusters and their nodes.
# EKS rejects DeleteCluster while a Fargate profile or node group is still
# present, including while that profile is already DELETING. Wait for those
# deletions to finish, then retry cluster deletion.
set -euo pipefail

leftover_clusters() {
  aws eks list-clusters --query 'clusters' --output text | tr '\t' '\n' | awk '/^e2e-ast-[0-9]+$/'
}

wait_fargate_profiles_gone() {
  local cluster="$1"
  local profile status
  local profiles
  profiles=$(aws eks list-fargate-profiles --cluster-name "$cluster" --query 'fargateProfileNames' --output text || true)
  for profile in $profiles; do
    if [ -z "$profile" ] || [ "$profile" = "None" ]; then
      continue
    fi
    status=$(aws eks describe-fargate-profile --cluster-name "$cluster" --fargate-profile-name "$profile" --query 'fargateProfile.status' --output text 2>/dev/null || echo GONE)
    echo "Fargate profile $cluster/$profile is $status"
    if [ "$status" != "DELETING" ] && [ "$status" != "GONE" ]; then
      aws eks delete-fargate-profile --cluster-name "$cluster" --fargate-profile-name "$profile" >/dev/null
    fi
    if [ "$status" != "GONE" ]; then
      aws eks wait fargate-profile-deleted --cluster-name "$cluster" --fargate-profile-name "$profile"
    fi
    echo "Fargate profile $cluster/$profile is gone"
  done
}

wait_nodegroups_gone() {
  local cluster="$1"
  local nodegroup status
  local nodegroups
  nodegroups=$(aws eks list-nodegroups --cluster-name "$cluster" --query 'nodegroups' --output text || true)
  for nodegroup in $nodegroups; do
    if [ -z "$nodegroup" ] || [ "$nodegroup" = "None" ]; then
      continue
    fi
    status=$(aws eks describe-nodegroup --cluster-name "$cluster" --nodegroup-name "$nodegroup" --query 'nodegroup.status' --output text 2>/dev/null || echo GONE)
    echo "Node group $cluster/$nodegroup is $status"
    if [ "$status" != "DELETING" ] && [ "$status" != "GONE" ]; then
      aws eks delete-nodegroup --cluster-name "$cluster" --nodegroup-name "$nodegroup" >/dev/null
    fi
    if [ "$status" != "GONE" ]; then
      aws eks wait nodegroup-deleted --cluster-name "$cluster" --nodegroup-name "$nodegroup"
    fi
    echo "Node group $cluster/$nodegroup is gone"
  done
}

delete_cluster_with_retry() {
  local cluster="$1"
  local status attempt
  for attempt in $(seq 1 20); do
    status=$(aws eks describe-cluster --name "$cluster" --query 'cluster.status' --output text 2>/dev/null || echo GONE)
    if [ "$status" = "GONE" ] || [ "$status" = "DELETING" ]; then
      return 0
    fi
    if aws eks delete-cluster --name "$cluster"; then
      return 0
    fi
    echo "Cluster $cluster is $status; delete retry $attempt"
    wait_fargate_profiles_gone "$cluster"
    wait_nodegroups_gone "$cluster"
    sleep 15
  done
  echo "Failed to delete cluster $cluster"
  return 1
}

for cluster in $(leftover_clusters); do
  echo "Cleaning leftover cluster $cluster"
  instance_ids=$(aws ec2 describe-instances \
    --filters "Name=tag:kubernetes.io/cluster/${cluster},Values=owned" \
              "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].InstanceId' --output text)
  if [ -n "$instance_ids" ] && [ "$instance_ids" != "None" ]; then
    echo "Terminating instances: $instance_ids"
    aws ec2 terminate-instances --instance-ids $instance_ids >/dev/null
  fi
  wait_fargate_profiles_gone "$cluster"
  wait_nodegroups_gone "$cluster"
  delete_cluster_with_retry "$cluster"
  aws eks wait cluster-deleted --name "$cluster"
  echo "Cluster $cluster is gone"
done

# list-clusters can still return a name for a short time after
# wait cluster-deleted returns. Recheck before treating that as a leak.
remaining=""
for _ in $(seq 1 18); do
  remaining=$(leftover_clusters || true)
  if [ -z "$remaining" ]; then
    break
  fi
  echo "e2e-ast clusters still listed, rechecking: $remaining"
  sleep 10
done
if [ -n "$remaining" ]; then
  echo "e2e-ast clusters still present:"
  echo "$remaining"
  exit 1
fi

# Snapshot buckets keep microVM assets and actor checkpoints. Crossplane
# cannot delete a bucket that is not empty, so remove any that the live
# run left behind.
buckets=$(aws s3api list-buckets --query 'Buckets[].Name' --output text | tr '\t' '\n' | awk '/^hops-ate-e2e-ast-[0-9]+$/')
for bucket in $buckets; do
  echo "Deleting leftover bucket $bucket"
  aws s3 rm "s3://$bucket" --recursive >/dev/null || true
  aws s3api delete-bucket --bucket "$bucket"
done
echo "No leftover e2e-ast clusters remain"
