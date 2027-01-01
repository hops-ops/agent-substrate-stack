#!/bin/sh
# Install runsc on this node for the live e2e. gvisor-stack is unpublished, so
# the fixture provides the runtime that RuntimeClass gvisor expects.
set -eu

REL=20241210.0
BASE="https://storage.googleapis.com/gvisor/releases/release/${REL}/x86_64"
MARKER=/host/etc/containerd/e2e-runsc-installed

if [ -f "$MARKER" ]; then
  echo "runsc already installed"
  exit 0
fi

mkdir -p /host/usr/local/bin
cd /tmp
for bin in runsc containerd-shim-runsc-v1; do
  curl -fsSL -o "$bin" "${BASE}/${bin}"
  curl -fsSL -o "${bin}.sha512" "${BASE}/${bin}.sha512"
  sha512sum -c "${bin}.sha512"
  install -m 0755 "$bin" "/host/usr/local/bin/${bin}"
done

CONFIG=/host/etc/containerd/config.toml
if ! grep -q 'runtimes.runsc' "$CONFIG"; then
  # EKS AL2023 containerd accepts the v2 CRI plugin id and rewrites it on start.
  cat >> "$CONFIG" <<'EOF'

[plugins."io.containerd.grpc.v1.cri".containerd.runtimes.runsc]
  runtime_type = "io.containerd.runsc.v1"
EOF
fi

# Restart the host containerd so the new runtime is registered.
nsenter -t 1 -m -u -i -n -- systemctl restart containerd
touch "$MARKER"
echo "runsc ${REL} installed"
