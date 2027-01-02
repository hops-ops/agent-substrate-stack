# Tests

## Unit tests

```bash
make render
make validate
make test
```

## Live e2e

Creates an EKS 1.37 cluster with self-managed Karpenter, installs kata-stack
nested-virtualization nodes, installs `GVisorStack` from
`ghcr.io/hops-ops/gvisor-stack:pr-1-6b4b95afce3485fd639e3459f54c09c6481f1955`,
applies AgentSubstrateStack, and runs the verifier Job. The Job writes its log
to ConfigMap `e2e-verify-result`. The stack's Kata node seed launches the first
nested-virtualization node. The e2e does not create its own placeholder pod.

```bash
make e2e
```
