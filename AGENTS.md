# AGENTS

- Avoid Upbound-hosted configuration packages (paid-account restrictions). Favor crossplane-contrib packages.
- Target Crossplane 2+: do not set deletionPolicy on managed resources; use managementPolicies and defaults.
- Pin Agent Substrate to a released version. The control plane namespace is `ate-system`.
- Do not install gVisor or Kata. Consume RuntimeClass `gvisor` from `hops-ops/gvisor-stack` and Kata nested-virtualization nodes from `hops-ops/kata-stack`.
- EKS must be 1.37 or later. PodCertificateRequest and ClusterTrustBundle are GA there. EKS 1.36 cannot enable those APIs.
- kagent is an optional overlay (`spec.kagent.enabled`, default false). It must not install a second Substrate.
- This stack must stay removable without affecting `hops-ops/agent-sandbox-stack`.
