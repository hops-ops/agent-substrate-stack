#!/usr/bin/env bash
# Empty throwaway snapshot buckets after the verifier finishes.
# Crossplane cannot delete an S3 bucket that still contains snapshot or
# microVM asset objects, and the e2e cleanup waits for every managed
# resource to disappear.
set -euo pipefail

if ! command -v kubectl >/dev/null 2>&1; then
  mkdir -p "$HOME/bin"
  curl -fsSL -o "$HOME/bin/kubectl" "https://dl.k8s.io/release/$(curl -fsSL https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl"
  chmod +x "$HOME/bin/kubectl"
  export PATH="$HOME/bin:$PATH"
fi

empty_bucket() {
  local bucket="$1"
  if ! aws s3api head-bucket --bucket "$bucket" >/dev/null 2>&1; then
    return 0
  fi
  echo "Emptying s3://$bucket"
  aws s3 rm "s3://$bucket" --recursive >/dev/null || true
  # Versioned leftovers also keep DeleteBucket from succeeding.
  local versions
  versions=$(aws s3api list-object-versions --bucket "$bucket" --output json 2>/dev/null || echo '{}')
  printf '%s' "$versions" | jq -r '
    (.Versions // [])[], (.DeleteMarkers // [])[]
    | [.Key, .VersionId] | @tsv
  ' | while IFS=$'\t' read -r key version; do
    if [ -n "$key" ] && [ -n "$version" ]; then
      aws s3api delete-object --bucket "$bucket" --key "$key" --version-id "$version" >/dev/null || true
    fi
  done
}

verify_finished() {
  local cluster="$1"
  aws eks update-kubeconfig --name "$cluster" --region "${AWS_REGION:-us-east-2}" >/dev/null
  kubectl -n default get configmap e2e-verify-result >/dev/null 2>&1
}

cluster_status() {
  local cluster="$1"
  local status
  if ! status=$(aws eks describe-cluster --name "$cluster" --query 'cluster.status' --output text 2>/dev/null); then
    # A failed describe is not proof that the cluster is gone.
    echo UNKNOWN
    return 0
  fi
  echo "$status"
}

seen=""
gone_checks=0
for _ in $(seq 1 320); do
  clusters=$(aws eks list-clusters --query 'clusters' --output text | tr '\t' '\n' | awk '/^e2e-ast-[0-9]+$/')
  for cluster in $clusters; do
    status=$(cluster_status "$cluster")
    if [ "$status" = "ACTIVE" ] && verify_finished "$cluster"; then
      empty_bucket "hops-ate-$cluster"
      seen=yes
    elif [ "$status" = "DELETING" ]; then
      empty_bucket "hops-ate-$cluster"
      seen=yes
    fi
  done
  # Keep emptying after the verifier finishes. The test can still write
  # snapshot objects after the first empty, and cleanup starts later.
  buckets=$(aws s3api list-buckets --query 'Buckets[].Name' --output text | tr '\t' '\n' | awk '/^hops-ate-e2e-ast-[0-9]+$/')
  for bucket in $buckets; do
    cluster=${bucket#hops-ate-}
    status=$(cluster_status "$cluster")
    if [ "$status" = "DELETING" ]; then
      empty_bucket "$bucket"
      seen=yes
    fi
  done
  if [ -z "$clusters" ]; then
    gone_checks=$((gone_checks + 1))
  else
    gone_checks=0
    seen=yes
  fi
  # One empty list is not enough. The cluster can be missing from a
  # single list-clusters response while it is still running.
  if [ -n "$seen" ] && [ "$gone_checks" -ge 6 ]; then
    echo "No e2e-ast cluster remains"
    exit 0
  fi
  sleep 20
done
echo "Timed out waiting to empty e2e snapshot buckets" >&2
exit 1
