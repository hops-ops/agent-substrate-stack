#!/usr/bin/env python3
"""Vendor Agent Substrate v1.1.0 manifests and render them as Crossplane Objects.

Reads a checkout of github.com/agent-substrate/substrate at v1.1.0, rewrites
published image references, switches snapshot storage to S3, and writes
functions/render/200-control-plane.yaml.gotmpl.
"""

from __future__ import annotations

import copy
import re
import sys
from pathlib import Path

import yaml

VERSION = "v1.1.0"
IMAGE_REPO = "ghcr.io/agent-substrate/substrate"
ROOT = Path(__file__).resolve().parents[1]
SRC = Path(sys.argv[1] if len(sys.argv) > 1 else "/tmp/refs/substrate")

KO_RE = re.compile(r"ko://go\.ate\.dev/substrate/([A-Za-z0-9_./-]+)")

FILES = [
    "manifests/ate-install/generated/ate.dev_workerpools.yaml",
    "manifests/ate-install/generated/ate.dev_sandboxconfigs.yaml",
    "manifests/ate-install/generated/role.yaml",
    "manifests/ate-install/ate-system-namespace.yaml",
    "manifests/ate-install/pod-certificate-controller.yaml",
    "manifests/ate-install/ate-otel-config.yaml",
    "manifests/ate-install/ate-api-server.yaml",
    "manifests/ate-install/ate-idp-server.yaml",
    "manifests/ate-install/ate-controller.yaml",
    "manifests/ate-install/atelet.yaml",
    "manifests/ate-install/atenet-router.yaml",
    "manifests/ate-install/atenet-router-monitoring.yaml",
    "manifests/ate-install/atenet-egress.yaml",
    "manifests/ate-install/ate-system-networkpolicies.yaml",
    "manifests/ate-install/sandboxconfig-validation.yaml",
    "manifests/ate-install/sandboxconfig-gvisor.yaml",
    "manifests/egress-credential-injection/k8s-credential-provider.yaml",
]


def image_for(pkg: str) -> str:
    return f"{IMAGE_REPO}/{pkg.rsplit('/', 1)[-1]}:{VERSION}"


def rewrite_images(text: str) -> str:
    text = KO_RE.sub(lambda m: image_for(m.group(1)), text)
    text = text.replace(
        "${ENVOY_DATAPLANE_IMAGE}",
        f"{IMAGE_REPO}/envoy-dataplane:{VERSION}",
    )
    return text


def patch_s3(doc: dict) -> None:
    """Point objectstore-plugin sidecars at S3. Region is filled at render time."""
    spec = (
        doc.get("spec", {})
        .get("template", {})
        .get("spec", {})
    )
    for key in ("initContainers", "containers"):
        for container in spec.get(key) or []:
            if container.get("name") != "objectstore-plugin":
                continue
            env = container.setdefault("env", [])
            found = False
            for item in env:
                if item.get("name") == "ATE_STORAGE_BACKEND":
                    item["value"] = "s3"
                    found = True
            if not found:
                env.append({"name": "ATE_STORAGE_BACKEND", "value": "s3"})
            env.append({"name": "AWS_REGION", "value": "__AWS_REGION__"})
            env.append({"name": "AWS_DEFAULT_REGION", "value": "__AWS_REGION__"})


def patch_router(text: str) -> str:
    needle = '        - "--ingress-client-ca-file=/run/podidentity.podcert.ate.dev/trust-bundle.pem"\n'
    insert = needle + '        - "--ingress-allowed-spiffe-ids=__INGRESS_SPIFFE__"\n'
    if needle not in text:
        raise SystemExit("atenet-router ingress marker not found")
    return text.replace(needle, insert, 1)


def patch_egress(text: str) -> str:
    flags = (
        "        - --credential-provider-name=k8s.io\n"
        "        - --credential-provider-address=k8s-credential-provider.ate-system.svc:50051\n"
        "        - --credential-provider-server-name=k8s-credential-provider.ate-system.svc\n"
        "        - --credential-provider-ca-file=/run/servicedns.podcert.ate.dev/trust-bundle.pem\n"
        "        - --credential-provider-client-cert=/run/podidentity.podcert.ate.dev/credential-bundle.pem\n"
    )
    lines = []
    replaced = 0
    for line in text.splitlines(keepends=True):
        if line.strip().startswith("#ATE_EGRESS_INJECT_FLAGS"):
            lines.append(flags)
            replaced += 1
        else:
            lines.append(line)
    if replaced != 1:
        raise SystemExit(f"expected 1 egress inject marker, found {replaced}")
    return "".join(lines)


def patch_eks_credential_provider(doc: dict) -> None:
    """Point atelet at the EKS kubelet image credential provider.

    Upstream mounts GKE paths. EKS AL2023 nodes keep the provider binary and
    config under /etc/eks/image-credential-provider/.
    """
    if doc.get("kind") != "DaemonSet" or doc.get("metadata", {}).get("name") != "atelet":
        return
    volumes = (
        doc.get("spec", {})
        .get("template", {})
        .get("spec", {})
        .get("volumes")
        or []
    )
    for volume in volumes:
        host_path = volume.get("hostPath")
        if not host_path:
            continue
        if volume.get("name") == "image-credential-provider-bin":
            host_path["path"] = "/etc/eks/image-credential-provider"
            host_path["type"] = "Directory"
        elif volume.get("name") == "image-credential-provider-config":
            host_path["path"] = "/etc/eks/image-credential-provider/config.json"
            host_path["type"] = "File"
    spec = doc.setdefault("spec", {}).setdefault("template", {}).setdefault("spec", {})
    tolerations = spec.setdefault("tolerations", [])
    existing = {(item.get("key"), item.get("value")) for item in tolerations}
    for key in (
        "gvisor.hops.ops.com.ai/enabled",
        "gvisor.hops.ops.com.ai/enabled-not-ready",
        "kata.hops.ops.com.ai/enabled",
        "kata.hops.ops.com.ai/enabled-not-ready",
    ):
        if (key, "true") in existing:
            continue
        tolerations.append({
            "key": key,
            "operator": "Equal",
            "value": "true",
            "effect": "NoSchedule",
        })


def patch_api_bootstrap_owners(doc: dict) -> None:
    """Require the bootstrap owner flag that ate-setup injects at install time.

    ate-api-server exits unless --authz-bootstrap-owners lists at least one
    principal. The render template fills the value from spec.
    """
    if doc.get("kind") != "Deployment" or doc.get("metadata", {}).get("name") != "ate-api-server":
        return
    containers = (
        doc.get("spec", {})
        .get("template", {})
        .get("spec", {})
        .get("containers")
        or []
    )
    for container in containers:
        if container.get("name") != "ate-api-server":
            continue
        args = [arg for arg in (container.get("args") or []) if not str(arg).startswith("--authz-bootstrap-owners=")]
        args.append("--authz-bootstrap-owners={{ $state.authzBootstrapOwners | join \",\" }}")
        container["args"] = args


def patch_idp_issuer(doc: dict) -> None:
    """Set the actor JWT issuer that ate-setup injects at install time.

    The published ate-idp-server manifest omits --issuer. The v1.1.0 binary
    exits unless that flag matches ate-api-server's actor JWT issuer.
    """
    if doc.get("kind") != "Deployment" or doc.get("metadata", {}).get("name") != "ate-idp-server":
        return
    containers = (
        doc.get("spec", {})
        .get("template", {})
        .get("spec", {})
        .get("containers")
        or []
    )
    for container in containers:
        if container.get("name") != "ate-idp-server":
            continue
        args = [arg for arg in (container.get("args") or []) if not str(arg).startswith("--issuer=")]
        args.append("--issuer=https://idp.ate-system.svc")
        container["args"] = args


def patch_otel(doc: dict) -> None:
    if doc.get("kind") == "ConfigMap" and doc.get("metadata", {}).get("name") == "ate-otel-config":
        # The upstream ConfigMap points at GKE managed OpenTelemetry. EKS has no
        # such collector, and an unreachable endpoint drops spans without
        # blocking startup. Leave the key present and empty.
        doc.setdefault("data", {})["OTEL_EXPORTER_OTLP_ENDPOINT"] = ""


def load_docs(path: Path) -> list[dict]:
    text = path.read_text()
    text = rewrite_images(text)
    if path.name == "atenet-router.yaml":
        text = patch_router(text)
    if path.name == "atenet-egress.yaml":
        text = patch_egress(text)
    docs = []
    for doc in yaml.safe_load_all(text):
        if not doc:
            continue
        if doc.get("kind") == "PodMonitoring":
            # GKE Managed Prometheus CRD. EKS clusters do not serve it, and an
            # unready PodMonitoring keeps AgentSubstrateStack from becoming Ready.
            continue
        patch_otel(doc)
        patch_eks_credential_provider(doc)
        patch_api_bootstrap_owners(doc)
        patch_idp_issuer(doc)
        if doc.get("kind") in ("Deployment", "DaemonSet"):
            patch_s3(doc)
        docs.append(doc)
    return docs


def resource_name(doc: dict, index: int) -> str:
    kind = doc.get("kind", "obj").lower()
    name = doc.get("metadata", {}).get("name", f"item{index}")
    raw = f"substrate-{kind}-{name}"
    raw = re.sub(r"[^a-z0-9.-]", "-", raw.lower())
    return raw[:240]


def emit_object(doc: dict, index: int) -> str:
    body = yaml.safe_dump(doc, sort_keys=False)
    indented = "\n".join(("      " + line if line else line) for line in body.splitlines())
    ann = resource_name(doc, index)
    return (
        "---\n"
        "apiVersion: kubernetes.m.crossplane.io/v1alpha1\n"
        "kind: Object\n"
        "metadata:\n"
        f"  name: {{{{ $state.name }}}}-{ann}\n"
        "  annotations:\n"
        f'    {{{{ setResourceNameAnnotation "{ann}" }}}}\n'
        "  labels: {{ $state.labels | toJson }}\n"
        "spec:\n"
        "  managementPolicies: {{ $state.managementPolicies | toJson }}\n"
        "  forProvider:\n"
        "    manifest:\n"
        f"{indented}\n"
        "  providerConfigRef:\n"
        "    name: {{ $state.kubernetesProviderConfigRef.name }}\n"
        "    kind: {{ $state.kubernetesProviderConfigRef.kind }}\n"
    )


def main() -> None:
    if not (SRC / "manifests/ate-install/ate-api-server.yaml").exists():
        raise SystemExit(f"substrate checkout not found at {SRC}")
    docs: list[dict] = []
    for rel in FILES:
        docs.extend(load_docs(SRC / rel))

    out_dir = ROOT / "manifests" / VERSION
    out_dir.mkdir(parents=True, exist_ok=True)
    bundle = out_dir / "control-plane.yaml"
    bundle.write_text(yaml.safe_dump_all(docs, sort_keys=False))

    setup_src = SRC / "pkg/postgressetup/setup.sql"
    (ROOT / "manifests" / "setup.sql").write_text(setup_src.read_text())

    microvm = (SRC / "manifests/ate-install/sandboxconfig-microvm.yaml.tmpl").read_text()
    (out_dir / "sandboxconfig-microvm.yaml.tmpl").write_text(microvm)

    parts = [
        "# Code generated by hack/vendor-substrate.py. DO NOT EDIT.\n",
        "# Agent Substrate v1.1.0 control plane, S3 snapshot storage, k8s.io credential provider.\n",
        "# Region and ingress SPIFFE IDs are filled from $state at render time.\n",
    ]
    rendered = []
    for i, doc in enumerate(docs):
        rendered.append(emit_object(doc, i))
    text = "".join(parts) + "".join(rendered)
    # Use $state directly. function-go-templating concatenates every template,
    # and a comment that evaluates a variable before it is assigned fails render.
    text = text.replace("__AWS_REGION__", "{{ $state.snapshotStorage.region }}")
    text = text.replace("__INGRESS_SPIFFE__", '{{ $state.ingressAllowedSPIFFEIDs | join "," }}')
    (ROOT / "functions/render/200-control-plane.yaml.gotmpl").write_text(text)
    print(f"wrote {len(docs)} objects from Substrate {VERSION}")


if __name__ == "__main__":
    main()
