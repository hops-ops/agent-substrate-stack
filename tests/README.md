# Tests

## Unit tests

```bash
make render
make validate
make test
```

## Live e2e

Creates an EKS 1.37 cluster with self-managed Karpenter, installs kata-stack
nested-virtualization nodes, installs a `gvisor` RuntimeClass, applies
AgentSubstrateStack, and runs the verifier Job. The Job writes its log to
ConfigMap `e2e-verify-result`.

gvisor-stack had no published package when this test was written, so the e2e
creates RuntimeClass `gvisor` and installs runsc on nodes itself. Replace that
fixture with `ghcr.io/hops-ops/gvisor-stack` once that package is published.

```bash
make e2e
```
