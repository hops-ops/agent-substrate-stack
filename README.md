# agent-substrate-stack

Installs [Agent Substrate](https://github.com/agent-substrate/substrate) v1.1.0
on EKS clusters that run self-managed Karpenter. Production `hops` is not Auto
Mode.

**API group:** `hops.ops.com.ai`

## What it creates

| Resource | Purpose |
|---|---|
| Substrate v1.1.0 control plane | `atecontroller`, `ate-api-server`, `ate-idp-server`, `atelet`, `atenet-router`, `atenet-egress`, pod certificate controller |
| Embedded `PSQLCluster` | CloudNativePG database for actor state and the embedded OpenFGA store. Set `database.mode: external` to use an existing psql-stack cluster |
| S3 bucket and Pod Identity | Snapshot storage for suspend/resume. Substrate stores snapshots in object storage, not EBS |
| `WorkerPool` `gvisor` | Warm gVisor workers on gvisor-stack nodes |
| `WorkerPool` `microvm` | Warm microVM workers on kata-stack nested-virtualization nodes |
| Kata node seed | Default-on low-priority Deployment that selects the Kata pool without requesting `ate.dev/kvm` |
| `SandboxConfig` | Upstream gVisor config plus a microVM config whose assets are staged to S3 |
| Credential provider | Kubernetes Secrets provider with a default-deny atespace policy |
| Optional kagent | `spec.kagent.enabled` installs kagent 1.1.1 against this Substrate. Off by default |

Actors start with no egress policy. DNS for unmatched hosts returns NXDOMAIN,
and the egress gateway denies unmatched HTTP. That is the default-deny posture.
Credential injection replaces a placeholder header at the gateway, so the actor
never sees the raw secret.

## Backends

This stack does not install gVisor or Kata.

- gVisor workers expect RuntimeClass `gvisor` and nodes labeled
  `gvisor.hops.ops.com.ai/enabled=true` from [`hops-ops/gvisor-stack`](https://github.com/hops-ops/gvisor-stack).
  Those nodes are tainted `gvisor.hops.ops.com.ai/enabled=true:NoSchedule`.
- microVM workers expect kata-stack nested-virtualization nodes labeled
  `kata.hops.ops.com.ai/enabled=true` and tainted
  `kata.hops.ops.com.ai/enabled=true:NoSchedule`. Kata Containers themselves
  come from [`hops-ops/kata-stack`](https://github.com/hops-ops/kata-stack).
  A microVM worker requests `ate.dev/kvm`. `atelet` advertises that device
  only after it starts on a node, and Karpenter will not launch the first
  Kata node for a resource no instance type advertises yet. The stack
  therefore runs a low-priority seed Deployment that selects the Kata pool
  and does not request KVM. Its replica count follows the microVM warm pool.
  Disable it with `spec.microvmPool.seed.enabled: false` when Kata nodes are
  already present.

Removing AgentSubstrateStack does not remove Agent Sandbox. `agent-sandbox-stack`
owns `agents.x-k8s.io` and does not depend on Substrate.

## Kubernetes version

EKS must be 1.37 or later. Substrate needs `PodCertificateRequest` and
`ClusterTrustBundle`, which are GA and enabled by default on 1.37. They stay
off on EKS 1.36, and EKS does not expose the feature gates. Production hops
can stay on 1.36; this stack is for clusters that have moved to 1.37.

`aws-eks-cluster` accepts `spec.version: "1.37"`. Its examples still say 1.35.
The e2e sets 1.37 and leaves add-on versions unset so EKS selects the 1.37
defaults.

## Relation to the other agent runtimes

`agent-sandbox-stack` runs one sandbox Pod per claim. `openshell-stack` adds
the OpenShell gateway on top of that controller. Agent Substrate is the
alternative runtime: many idle actors share a small warm pool, suspend to S3,
and resume in place. kagent 1.x runs agents on Substrate. holmes-stack can
later target the same actors. Neither integration is required to install this
stack.

## Usage

```yaml
apiVersion: hops.ops.com.ai/v1alpha1
kind: AgentSubstrateStack
metadata:
  name: agent-substrate
spec:
  clusterName: my-cluster
  snapshotStorage:
    region: us-east-2
```

Install `psql-stack` (`PSQLStack`) on the workload cluster before the embedded
database can become ready. The embedded cluster uses StorageClass `psql`.
On self-managed Karpenter clusters, set that class to the standard EBS CSI
provisioner `ebs.csi.aws.com`. The psql-stack default provisioner is the EKS
Auto Mode driver, which does not bind volumes on those nodes. Allow ingress
clients with `spec.ingressAllowedSPIFFEIDs`. `spec.authzBootstrapOwners`
defaults to `system:serviceaccount:ate-system:ate-client`, which `kubectl ate`
uses when `--token-file` is omitted. Replace that list on a shared cluster.

## Development

```bash
make render
make validate
make test
make e2e
```

## E2E

The live test creates `e2e-ast-<digits>` in account `034489662075`, region
`us-east-2`, on Kubernetes 1.37. The verifier proves warm workers exist before
any actor, a gVisor actor sees a gVisor kernel, a microVM actor sees a guest
kernel different from the host, suspend/resume keeps filesystem state and
records resume latency, disallowed egress fails, an injected credential works
without the raw value appearing in the actor, and cleans up. Leftover cleanup
deletes any remaining `e2e-ast-*` clusters.

The live e2e installs `ghcr.io/hops-ops/gvisor-stack` and a `GVisorStack`
so RuntimeClass `gvisor` and runsc come from that package.

## License

Apache-2.0
