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
    # A Running pod is not yet a schedulable worker. The pool reports ready
    # only after the pod is Ready and the worker has registered.
    ready=$(kubectl -n ate-workers get workerpool "$pool" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
    pods=$(kubectl -n ate-workers get pods -l "ate.dev/worker-pool=${pool}" --field-selector=status.phase=Running -o name 2>/dev/null | wc -l)
    if [ "${ready:-0}" -ge 1 ] && [ "$pods" -ge 1 ]; then
      log "warm pool ${pool} has ${pods} running worker pods and ${ready} ready"
      return 0
    fi
    i=$((i+1))
    sleep 10
  done
  kubectl -n ate-workers get pods -o wide || true
  kubectl get workerpool -A || true
  fail "warm pool ${pool} had no ready workers before any actor"
}

dump_placement() {
  kubectl ate get actor-templates -a e2e || true
  kubectl ate get actors -a e2e || true
  kubectl ate get workers -o yaml || true
  kubectl -n ate-workers get workerpool,pods -o wide || true
  echo "=== gvisor worker logs ==="
  kubectl -n ate-workers logs deploy/gvisor --all-containers --tail=200 || true
  echo "=== microvm worker logs ==="
  kubectl -n ate-workers logs deploy/microvm --all-containers --tail=200 || true
  actors=$(kubectl ate get actors -a e2e -o json 2>/dev/null | jq -r '.actors[]?.metadata.name // empty' 2>/dev/null || true)
  for actor in $actors; do
    echo "=== actor logs ${actor} ==="
    kubectl ate logs actor "$actor" -a e2e || true
  done
}

wait_golden() {
  name="$1"
  i=0
  while [ "$i" -lt 90 ]; do
    json=$(kubectl ate get actor-template "$name" -a e2e -o json 2>/dev/null || true)
    tag=$(printf '%s' "$json" | jq -r '.actorTemplates[0].status.goldenSnapshotStatus.goldenTag.name // .status.goldenSnapshotStatus.goldenTag.name // empty' 2>/dev/null || true)
    err=$(printf '%s' "$json" | jq -r '.actorTemplates[0].status.goldenSnapshotStatus.errorMessage // .status.goldenSnapshotStatus.errorMessage // empty' 2>/dev/null || true)
    if [ -n "$err" ]; then
      printf '%s\n' "$json"
      dump_placement
      fail "golden snapshot for ${name} failed: ${err}"
    fi
    if [ -n "$tag" ]; then
      log "golden snapshot ${name}: ${tag}"
      return 0
    fi
    i=$((i+1))
    sleep 10
  done
  kubectl ate get actor-template "$name" -a e2e -o yaml || true
  dump_placement
  fail "golden snapshot for ${name} was not ready"
}

resume_actor() {
  name="$1"
  if ! kubectl ate resume actor "$name" -a e2e; then
    dump_placement
    fail "resume ${name} failed"
  fi
  state=$(kubectl ate get actor "$name" -a e2e -o json 2>/dev/null | jq -r '.status.state // .actors[0].status.state // empty' 2>/dev/null || true)
  case "$state" in
    ACTOR_STATE_CRASHED)
      dump_placement
      fail "actor ${name} entered terminal state ${state}"
      ;;
  esac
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
    # https rules terminate TLS at the egress gateway. BusyBox wget honors
    # SSL_CERT_FILE, and the projected bundle contains the gateway CA.
    export SSL_CERT_FILE=/run/ate/egress-trust-bundle/trust-bundle.pem
    # The pinned Alpine image has no httpd applet. busybox nc can listen on
    # port 80 because the actor runs as root. Start it before the egress
    # probes so the wakeup probe is not waiting on those requests.
    cat > /data/serve-http << 'EOS'
    #!/bin/sh
    read -r line
    path=\$(printf '%s' "\$line" | awk '{print \$2}')
    file="/data\${path}"
    if [ -f "\$file" ]; then
      body=\$(cat "\$file")
      len=\$(printf '%s' "\$body" | wc -c | tr -d ' ')
      printf 'HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: %s\r\nConnection: close\r\n\r\n%s' "\$len" "\$body"
    else
      printf 'HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'
    fi
    EOS
    chmod +x /data/serve-http
    nc -lk -p 80 -e /data/serve-http &
    (wget -q -O /data/denied -T 5 http://example.com || echo denied > /data/denied)
    if wget -q -O /data/allowed -T 8 https://example.com 2>/data/allowed-err; then
      echo allowed-ok >> /data/allowed
    else
      echo allowed-fail > /data/allowed
    fi
    injected=\$(wget -q -O - -T 8 --header "Authorization: placeholder" https://httpbin.org/headers 2>/data/injected-err || true)
    case "\$injected" in
      *placeholder*) echo injected-fail > /data/injected ;;
      *Bearer*) echo injected-ok > /data/injected ;;
      *) echo injected-fail > /data/injected ;;
    esac
    wait
  wakeupProbe:
    httpGet:
      path: /marker
      port: 80
  volumeMounts:
  - name: data
    mountPath: /data
  - name: system-info
    mountPath: /run/ate
resources:
  limits:
    cpuMillicores: 500
    memoryBytes: 268435456
snapshotConfig:
  preferredFidelity: SNAPSHOT_FIDELITY_ROOTFS
volumes:
- name: data
  durableDir: {}
- name: system-info
  systemInfo:
    dataSources:
    - trustBundle:
        names:
        - egress-mitm.ate.dev
        - system-roots.ate.dev
        path: egress-trust-bundle/trust-bundle.pem
EOF
  if ! kubectl ate create actor-template -f "/tmp/${name}.yaml"; then
    cat "/tmp/${name}.yaml" || true
    fail "create actor template ${name} failed"
  fi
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

# Kata nodes are launched by the stack's kata-seed Deployment. MicroVM workers
# also need atelet to advertise ate.dev/kvm on that node before they can schedule.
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
command -v jq >/dev/null || apk add --no-cache jq >/dev/null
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
# Template creation boots a golden actor on the matching warm worker. Resume
# the test actor only after that boot has released the worker.
wait_golden gvisor-probe
wait_golden microvm-probe

# Actors start with no egress policy, so every hostname is denied. Allow the
# hosts this test needs before the actor command runs on resume.
kubectl -n ate-system create secret generic e2e-api-token --from-literal=token=e2e-injected-secret-value --dry-run=client -o yaml | kubectl apply -f -
kubectl -n ate-system label secret e2e-api-token ate.dev/credential=true --overwrite
kubectl -n ate-system apply -f - <<'EOF'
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

kubectl ate create actor gvisor-1 --template=gvisor-probe -a e2e
cat > /tmp/egress-policy.yaml <<'EOF'
rules:
- https:
    hostnames: ["example.com"]
- https:
    hostnames: ["httpbin.org"]
    effects:
      replaceHeaders:
      - header: Authorization
        prefix: "Bearer "
        credentialUri: ate-secret://k8s.io/default/ate-system/e2e-api-token/token
EOF
kubectl ate create egress-policy gvisor-1 -a e2e -f /tmp/egress-policy.yaml
resume_actor gvisor-1
uname_g=$(fetch gvisor-1 uname)
log "gvisor uname: ${uname_g}"
echo "$uname_g" | grep -qiE 'gvisor|runsc' || fail "gVisor actor kernel did not look like gVisor/runsc: ${uname_g}"

kubectl ate create actor microvm-1 --template=microvm-probe -a e2e
resume_actor microvm-1
uname_m=$(fetch microvm-1 version)
host_kernel=$(kubectl get nodes -o jsonpath='{.items[0].status.nodeInfo.kernelVersion}')
log "microvm version: ${uname_m}"
log "host kernel: ${host_kernel}"
echo "$uname_m" | grep -q "$host_kernel" && fail "microVM guest kernel matched the host kernel ${host_kernel}"

marker=$(fetch gvisor-1 marker)
log "marker before suspend: ${marker}"
echo "$marker" | grep -q first || fail "filesystem marker missing before suspend"
kubectl ate suspend actor gvisor-1 -a e2e --mode=sync
start=$(awk '{printf "%d", $1 * 1000}' /proc/uptime)
resume_actor gvisor-1
marker2=$(fetch gvisor-1 marker)
end=$(awk '{printf "%d", $1 * 1000}' /proc/uptime)
latency=$((end-start))
log "resume latency ms: ${latency}"
echo "$marker2" | grep -q first || fail "filesystem marker lost across suspend/resume"

denied=$(fetch gvisor-1 denied)
allowed=$(fetch gvisor-1 allowed)
log "egress denied probe: ${denied}"
log "egress allowed probe: ${allowed}"
echo "$denied" | grep -q denied || fail "disallowed egress was not blocked"
if ! echo "$allowed" | grep -q allowed-ok; then
  log "allowed egress error: $(fetch gvisor-1 allowed-err)"
  fail "allowed egress did not succeed"
fi

# The actor sent Authorization: placeholder. The gateway replaces that header,
# and the actor records only whether the placeholder disappeared.
injected=$(fetch gvisor-1 injected)
log "credential injection probe: ${injected}"
if ! echo "$injected" | grep -q injected-ok; then
  log "credential injection error: $(fetch gvisor-1 injected-err)"
  fail "gateway did not inject the credential"
fi
for path in marker uname version denied allowed injected; do
  served=$(fetch gvisor-1 "$path")
  echo "$served" | grep -q e2e-injected-secret-value && fail "raw credential was visible inside the actor"
done
log "raw credential was not present in actor files"

if kubectl get deploy -n kagent kagent-controller >/dev/null 2>&1; then
  kubectl -n kagent rollout status deploy/kagent-controller --timeout=5m
  log "kagent controller is ready on this Substrate install"
fi

log "PASS"
