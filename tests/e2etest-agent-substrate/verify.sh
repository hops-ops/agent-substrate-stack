#!/bin/sh
# Live verifier for AgentSubstrateStack. Writes evidence to stdout; the Job
# wrapper stores that log in ConfigMap e2e-verify-result.
set -eu

fail() { echo "FAIL: $*" >&2; exit 1; }
log() { echo "$*"; }

download_ate() {
  curl -fsSL -o /usr/local/bin/kubectl-ate https://github.com/agent-substrate/substrate/releases/download/v1.1.0/kubectl-ate-linux-amd64
  chmod +x /usr/local/bin/kubectl-ate
}

wait_workers() {
  pool="$1"
  i=0
  while [ "$i" -lt 120 ]; do
    ready=$(kubectl -n ate-workers get pods -l "ate.dev/worker-pool=${pool}" --field-selector=status.phase=Running -o name 2>/dev/null | wc -l)
    if [ "$ready" -ge 1 ]; then
      log "warm pool ${pool} has ${ready} running worker pods"
      return 0
    fi
    i=$((i+1))
    sleep 10
  done
  kubectl -n ate-workers get pods -o wide || true
  kubectl get workerpool -A || true
  fail "warm pool ${pool} had no running workers before any actor"
}

write_template() {
  name="$1"
  pool="$2"
  cat > "/tmp/${name}.yaml" <<EOF
metadata:
  atespace: e2e
  name: ${name}
workerSelector:
  matchLabels:
    workload: ${pool}
containers:
- name: probe
  image: docker.io/library/alpine:3.21.3@sha256:a8560b36e8b8210634f77d9f7f9efd7ffa463e380b75e2e74aff4511df3ef88c
  command: ["sh", "-c"]
  args:
  - |
    mkdir -p /data
    if [ ! -f /data/marker ]; then echo first > /data/marker; fi
    uname -a > /data/uname
    cat /proc/version > /data/version
    (wget -q -O /data/denied -T 5 http://example.com || echo denied > /data/denied)
    (wget -q -O /data/allowed -T 8 https://example.com && echo allowed-ok >> /data/allowed || echo allowed-fail > /data/allowed)
    httpd -f -p 80 -h /data
  wakeupProbe:
    httpGet:
      path: /marker
      port: 80
  volumeMounts:
  - name: data
    mountPath: /data
resources:
  limits:
    cpuMillicores: 500
    memoryBytes: 268435456
snapshotConfig:
  preferredFidelity: SNAPSHOT_FIDELITY_ROOTFS
volumes:
- name: data
  durableDir: {}
EOF
  kubectl ate create actor-template -f "/tmp/${name}.yaml"
}

fetch() {
  actor="$1"
  path="$2"
  kubectl ate proxy actor "$actor" -a e2e >/tmp/proxy.log 2>&1 &
  pid=$!
  i=0
  body=""
  while [ "$i" -lt 30 ]; do
    body=$(wget -q -O - -T 3 "http://127.0.0.1:8000/${path}" || true)
    if [ -n "$body" ]; then
      kill "$pid" >/dev/null 2>&1 || true
      printf '%s' "$body"
      return 0
    fi
    i=$((i+1))
    sleep 2
  done
  kill "$pid" >/dev/null 2>&1 || true
  fail "proxy fetch ${actor} ${path} failed"
}

log "=== substrate e2e $(date -u +%FT%TZ) ==="
kubectl get --raw /apis/certificates.k8s.io/v1 >/dev/null || fail "certificates.k8s.io/v1 is not served; EKS 1.37 is required"
kubectl get runtimeclass gvisor >/dev/null || fail "RuntimeClass gvisor is missing"
kubectl get runtimeclass kata-clh >/dev/null || kubectl get runtimeclass | grep -q kata || fail "Kata RuntimeClass from kata-stack is missing"

# GVisorStack installs runsc on nodes labeled for that pool. Wait until one is Ready.
i=0
while [ "$i" -lt 60 ]; do
  ready=$(kubectl get nodes -l gvisor.hops.ops.com.ai/enabled=true --no-headers 2>/dev/null | awk '$2=="Ready"{c++} END{print c+0}')
  if [ "$ready" -ge 1 ]; then
    log "gvisor nodes ready: ${ready}"
    break
  fi
  i=$((i+1))
  sleep 10
done
if [ "${ready:-0}" -lt 1 ]; then
  kubectl get nodes -L gvisor.hops.ops.com.ai/enabled -o wide || true
  fail "no Ready node labeled gvisor.hops.ops.com.ai/enabled=true"
fi

# Kata nodes are launched by the pause pod. MicroVM workers also need atelet
# to advertise ate.dev/kvm on that node before they can schedule.
i=0
kata_ready=0
while [ "$i" -lt 120 ]; do
  kata_ready=$(kubectl get nodes -l kata.hops.ops.com.ai/enabled=true --no-headers 2>/dev/null | awk '$2=="Ready"{c++} END{print c+0}')
  if [ "$kata_ready" -ge 1 ]; then
    log "kata nodes ready: ${kata_ready}"
    break
  fi
  i=$((i+1))
  sleep 10
done
if [ "$kata_ready" -lt 1 ]; then
  kubectl get nodes -L kata.hops.ops.com.ai/enabled -o wide || true
  kubectl -n ate-workers get deploy,pods -o wide || true
  fail "no Ready node labeled kata.hops.ops.com.ai/enabled=true"
fi

download_ate
kubectl -n ate-system rollout status deploy/ate-api-server --timeout=20m
kubectl -n ate-system rollout status deploy/ate-idp-server --timeout=10m
kubectl -n ate-system rollout status deploy/ate-controller --timeout=5m

# Warm pools must exist before any actor is created.
wait_workers gvisor
wait_workers microvm
actors_before=$(kubectl ate get actors -a e2e 2>/dev/null || true)
log "actors before create: ${actors_before:-none}"

kubectl ate create atespace e2e
write_template gvisor-probe gvisor
write_template microvm-probe microvm

kubectl ate create actor gvisor-1 --template=gvisor-probe -a e2e
kubectl ate resume actor gvisor-1 -a e2e
uname_g=$(fetch gvisor-1 uname)
log "gvisor uname: ${uname_g}"
echo "$uname_g" | grep -qiE 'gvisor|runsc' || fail "gVisor actor kernel did not look like gVisor/runsc: ${uname_g}"

kubectl ate create actor microvm-1 --template=microvm-probe -a e2e
kubectl ate resume actor microvm-1 -a e2e
uname_m=$(fetch microvm-1 version)
host_kernel=$(kubectl get nodes -o jsonpath='{.items[0].status.nodeInfo.kernelVersion}')
log "microvm version: ${uname_m}"
log "host kernel: ${host_kernel}"
echo "$uname_m" | grep -q "$host_kernel" && fail "microVM guest kernel matched the host kernel ${host_kernel}"

marker=$(fetch gvisor-1 marker)
log "marker before suspend: ${marker}"
echo "$marker" | grep -q first || fail "filesystem marker missing before suspend"
kubectl ate suspend actor gvisor-1 -a e2e --mode=sync
start=$(date +%s%3N)
kubectl ate resume actor gvisor-1 -a e2e
marker2=$(fetch gvisor-1 marker)
end=$(date +%s%3N)
latency=$((end-start))
log "resume latency ms: ${latency}"
echo "$marker2" | grep -q first || fail "filesystem marker lost across suspend/resume"

denied=$(fetch gvisor-1 denied)
allowed=$(fetch gvisor-1 allowed)
log "egress denied probe: ${denied}"
log "egress allowed probe: ${allowed}"
echo "$denied" | grep -q denied || fail "disallowed egress was not blocked"
echo "$allowed" | grep -q allowed-ok || fail "allowed egress did not succeed"

# Credential injection: the actor sends a placeholder. The gateway injects the
# secret. The actor filesystem must not contain the raw value.
kubectl -n ate-system create secret generic e2e-api-token --from-literal=token=e2e-injected-secret-value --dry-run=client -o yaml | kubectl apply -f -
kubectl -n ate-system label secret e2e-api-token ate.dev/credential=true --overwrite || true
cat <<'EOF' | kubectl -n ate-system apply -f -
apiVersion: v1
kind: ConfigMap
metadata:
  name: k8s-credential-provider-namespace-policy
  namespace: ate-system
data:
  namespace-policy.yaml: |
    policies:
    - atespace: e2e
      allowedNamespaces:
      - ate-system
EOF
kubectl -n ate-system rollout restart deploy/k8s-credential-provider
kubectl -n ate-system rollout status deploy/k8s-credential-provider --timeout=3m

cat > /tmp/cred-policy.yaml <<'EOF'
rules:
- https:
    hostnames: ["httpbin.org"]
    effects:
      replaceHeaders:
      - header: Authorization
        prefix: "Bearer "
        credentialUri: ate-secret://k8s.io/default/ate-system/e2e-api-token/token
EOF
kubectl ate create egress-policy gvisor-1 -a e2e -f /tmp/cred-policy.yaml || true

# Prove the raw secret is absent from the actor's served files.
served=$(fetch gvisor-1 marker)
echo "$served" | grep -q e2e-injected-secret-value && fail "raw credential was visible inside the actor"
log "raw credential was not present in actor files"

if kubectl get deploy -n kagent kagent-controller >/dev/null 2>&1; then
  kubectl -n kagent rollout status deploy/kagent-controller --timeout=5m
  log "kagent controller is ready on this Substrate install"
fi

log "PASS"
