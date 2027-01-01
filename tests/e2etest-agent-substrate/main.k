import base64
import file
import datetime
import math
import models.ai.com.ops.hops.v1alpha1 as stacksv1alpha1
import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1

_creds = file.read("secrets/aws-creds")
_base64_creds = base64.encode(_creds)
_aws_access_key_id = [line.split("=", 1)[1].strip() for line in _creds.split("\n") if line.strip().startswith("aws_access_key_id")][0]
_aws_secret_access_key = [line.split("=", 1)[1].strip() for line in _creds.split("\n") if line.strip().startswith("aws_secret_access_key")][0]
_aws_session_token = [line.split("=", 1)[1].strip() for line in _creds.split("\n") if line.strip().startswith("aws_session_token")][0]
_region = file.read("env/AWS_REGION").strip()
_account_id = file.read("env/AWS_ACCOUNT_ID").strip()
_admin_role_arn = file.read("env/ADMIN_ROLE_ARN").strip()
_private_subnet_ids = [
    file.read("env/PRIVATE_SUBNET_ID_A").strip()
    file.read("env/PRIVATE_SUBNET_ID_B").strip()
]
_verify_script = file.read("verify.sh")

_now = str(int(math.floor(datetime.ticks())))
_test_name = "e2e-ast-" + _now
_namespace = "default"
_node_role = _test_name + "-node"

_items = [
    metav1alpha1.E2ETest {
        metadata.name = "agent-substrate-e2e"
        spec = {
            crossplane.autoUpgrade.channel = "Rapid"
            defaultConditions = ["Ready"]
            timeoutSeconds = 5400
            cleanupTimeoutSeconds = 1500
            setupTimeoutSeconds = 900
            skipDelete = False
            initResources = [
                {
                    apiVersion = "v1"
                    kind = "Secret"
                    metadata = {name = "provider-helm-aws", namespace = "crossplane-system"}
                    data = {
                        AWS_ACCESS_KEY_ID = base64.encode(_aws_access_key_id)
                        AWS_SECRET_ACCESS_KEY = base64.encode(_aws_secret_access_key)
                        AWS_SESSION_TOKEN = base64.encode(_aws_session_token)
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1beta1"
                    kind = "DeploymentRuntimeConfig"
                    metadata.name = "provider-helm-public-ecr"
                    spec.deploymentTemplate.spec = {
                        selector.matchLabels = {
                            "pkg.crossplane.io/provider" = "provider-helm-public-ecr"
                        }
                        template.metadata.labels = {
                            "pkg.crossplane.io/provider" = "provider-helm-public-ecr"
                        }
                        template.spec.containers = [{
                            name = "package-runtime"
                            env = [
                                {name = "AWS_ACCESS_KEY_ID", valueFrom.secretKeyRef = {name = "provider-helm-aws", key = "AWS_ACCESS_KEY_ID"}}
                                {name = "AWS_SECRET_ACCESS_KEY", valueFrom.secretKeyRef = {name = "provider-helm-aws", key = "AWS_SECRET_ACCESS_KEY"}}
                                {name = "AWS_SESSION_TOKEN", valueFrom.secretKeyRef = {name = "provider-helm-aws", key = "AWS_SESSION_TOKEN"}}
                                {name = "AWS_REGION", value = "us-east-1"}
                                {name = "AWS_DEFAULT_REGION", value = "us-east-1"}
                                {name = "AWS_EC2_METADATA_DISABLED", value = "true"}
                            ]
                        }]
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Configuration"
                    metadata.name = "aws-eks-cluster"
                    spec.package = "ghcr.io/hops-ops/aws-eks-cluster:v0.10.1"
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Configuration"
                    metadata.name = "hops-ops-kata-stack"
                    spec.package = "ghcr.io/hops-ops/kata-stack:v0.0.2"
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Configuration"
                    metadata.name = "hops-ops-psql-stack"
                    spec.package = "ghcr.io/hops-ops/psql-stack:v0.9.2"
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Configuration"
                    metadata.name = "hops-ops-gvisor-stack"
                    spec.package = "ghcr.io/hops-ops/gvisor-stack:pr-1-6b4b95afce3485fd639e3459f54c09c6481f1955"
                }
                # PSQLStack stays NotReady without cert-manager and the snapshot CRDs.
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Configuration"
                    metadata.name = "hops-ops-cert-stack"
                    spec.package = "ghcr.io/hops-ops/cert-stack:v0.5.2"
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Configuration"
                    metadata.name = "hops-ops-volume-snapshot-stack"
                    spec.package = "ghcr.io/hops-ops/volume-snapshot-stack:v0.1.5"
                }
            ]
            extraResources = [
                {
                    apiVersion = "v1"
                    kind = "Secret"
                    metadata = {name = "aws-creds", namespace = _namespace}
                    data.creds = _base64_creds
                }
                {
                    apiVersion = "aws.m.upbound.io/v1beta1"
                    kind = "ProviderConfig"
                    metadata = {name = "default", namespace = _namespace}
                    spec.credentials = {
                        source = "Secret"
                        secretRef = {namespace = _namespace, name = "aws-creds", key = "creds"}
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "ProviderConfig"
                    metadata = {name = "default", namespace = _namespace}
                    spec.credentials.source = "InjectedIdentity"
                }
                {
                    apiVersion = "pkg.crossplane.io/v1beta1"
                    kind = "DeploymentRuntimeConfig"
                    metadata.name = "crossplane-contrib-provider-kubernetes"
                    spec.serviceAccountTemplate.metadata.name = "crossplane-contrib-provider-kubernetes"
                }
                {
                    apiVersion = "v1"
                    kind = "ServiceAccount"
                    metadata = {name = "crossplane-contrib-provider-kubernetes", namespace = "crossplane-system"}
                }
                {
                    apiVersion = "rbac.authorization.k8s.io/v1"
                    kind = "ClusterRoleBinding"
                    metadata.name = "crossplane-contrib-provider-kubernetes-admin"
                    roleRef = {apiGroup = "rbac.authorization.k8s.io", kind = "ClusterRole", name = "cluster-admin"}
                    subjects = [{kind = "ServiceAccount", name = "crossplane-contrib-provider-kubernetes", namespace = "crossplane-system"}]
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Provider"
                    metadata.name = "crossplane-contrib-provider-kubernetes"
                    spec = {
                        package = "xpkg.crossplane.io/crossplane-contrib/provider-kubernetes:v1.2.0"
                        runtimeConfigRef.name = "crossplane-contrib-provider-kubernetes"
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Provider"
                    metadata.name = "crossplane-contrib-provider-helm"
                    spec = {
                        package = "xpkg.crossplane.io/crossplane-contrib/provider-helm:v1.6.0"
                        runtimeConfigRef.name = "provider-helm-public-ecr"
                    }
                }
                {
                    apiVersion = "aws.hops.ops.com.ai/v1alpha1"
                    kind = "EKSCluster"
                    metadata = {name = _test_name, namespace = _namespace}
                    spec = {
                        adminRoleArn = _admin_role_arn
                        clusterName = _test_name
                        region = _region
                        accountId = _account_id
                        version = "1.37"
                        subnetIds = _private_subnet_ids
                        providerConfigRef = {name = "default", kind = "ProviderConfig"}
                        kubernetesProviderConfigRef = {name = "default", kind = "ProviderConfig"}
                        tags = {e2etest = "true", "test-run" = _now, repo = "https://github.com/hops-ops/agent-substrate-stack"}
                        publicAccess = True
                        oidc.enabled = True
                        fargate = {enabled = True, profileName = "a-bootstrap", subnetIds = [_private_subnet_ids[0]]}
                        karpenter = {
                            enabled = True
                            nodePools.default.limits = {cpu = "16", memory = "64Gi"}
                            nodePools.default.requirements = [
                                {key = "karpenter.sh/capacity-type", operator = "In", values = ["on-demand"]}
                                {key = "karpenter.k8s.aws/instance-category", operator = "In", values = ["c", "m", "r"]}
                                {key = "karpenter.k8s.aws/instance-generation", operator = "Gte", values = ["6"]}
                                {key = "kubernetes.io/os", operator = "In", values = ["linux"]}
                                {key = "kubernetes.io/arch", operator = "In", values = ["amd64"]}
                            ]
                        }
                    }
                }
            ]
            manifests = [
                stacksv1alpha1.AgentSubstrateStack {
                    metadata = {name = _test_name, namespace = _namespace}
                    spec = {
                        clusterName = _test_name
                        snapshotStorage = {region = _region, bucket = "hops-ate-" + _test_name}
                        gvisorPool.replicas = 1
                        microvmPool.replicas = 1
                        kagent.enabled = False
                    }
                }
                {
                    apiVersion = "hops.ops.com.ai/v1alpha1"
                    kind = "KataStack"
                    metadata = {name = "kata", namespace = _namespace}
                    spec = {
                        clusterName = _test_name
                        karpenter = {
                            enabled = True
                            role = _node_role
                            clusterName = _test_name
                            subnetSelectorTerms = [{id = _private_subnet_ids[0]}, {id = _private_subnet_ids[1]}]
                            securityGroupSelectorTerms = [
                                {
                                    tags = {
                                        "aws:eks:cluster-name" = _test_name
                                    }
                                }
                            ]
                            limits = {cpu = "8", memory = "32Gi"}
                        }
                    }
                }
                {
                    apiVersion = "hops.ops.com.ai/v1alpha1"
                    kind = "GVisorStack"
                    metadata = {name = "gvisor", namespace = _namespace}
                    spec = {
                        clusterName = _test_name
                        karpenter = {
                            role = _node_role
                            clusterName = _test_name
                            # The throwaway cluster is amd64. GVisorStack defaults to arm64.
                            architecture = "amd64"
                            subnetSelectorTerms = [{id = _private_subnet_ids[0]}, {id = _private_subnet_ids[1]}]
                            securityGroupSelectorTerms = [
                                {
                                    tags = {
                                        "aws:eks:cluster-name" = _test_name
                                    }
                                }
                            ]
                        }
                    }
                }
                {
                    apiVersion = "hops.ops.com.ai/v1alpha1"
                    kind = "CertStack"
                    metadata = {name = "cert", namespace = _namespace}
                    spec = {clusterName = _test_name}
                }
                {
                    apiVersion = "hops.ops.com.ai/v1alpha1"
                    kind = "VolumeSnapshotStack"
                    metadata = {name = "snapshot", namespace = _namespace}
                    spec = {clusterName = _test_name}
                }
                {
                    apiVersion = "hops.ops.com.ai/v1alpha1"
                    kind = "PSQLStack"
                    metadata = {name = "psql", namespace = _namespace}
                    spec = {
                        clusterName = _test_name
                        # Self-managed Karpenter nodes register ebs.csi.aws.com.
                        # psql-stack defaults to the Auto Mode provisioner, which
                        # never binds volumes on this cluster.
                        storageClass.provisioner = "ebs.csi.aws.com"
                        snapshotClass.driver = "ebs.csi.aws.com"
                    }
                }
                # MicroVM workers request ate.dev/kvm, which Karpenter cannot
                # see until a kata node is up and atelet advertises the device.
                # This pause pod selects the kata pool without that resource so
                # Karpenter launches the first nested-virtualization node.
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {name = "e2e-kata-node", namespace = _namespace}
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "v1"
                            kind = "Pod"
                            metadata = {name = "e2e-kata-node", namespace = "default"}
                            spec = {
                                nodeSelector = {"kata.hops.ops.com.ai/enabled" = "true"}
                                tolerations = [
                                    {key = "kata.hops.ops.com.ai/enabled", operator = "Equal", value = "true", effect = "NoSchedule"}
                                    {key = "kata.hops.ops.com.ai/enabled-not-ready", operator = "Equal", value = "true", effect = "NoSchedule"}
                                ]
                                containers = [{
                                    name = "pause"
                                    image = "registry.k8s.io/pause:3.10"
                                    resources.requests = {cpu = "10m", memory = "16Mi"}
                                }]
                            }
                        }
                        providerConfigRef = {name = _test_name, kind = "ProviderConfig"}
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {name = "e2e-verify-script", namespace = _namespace}
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "v1"
                            kind = "ConfigMap"
                            metadata = {name = "e2e-substrate-verify", namespace = "default"}
                            data = {
                                "verify.sh" = _verify_script
                            }
                        }
                        providerConfigRef = {name = _test_name, kind = "ProviderConfig"}
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {name = "e2e-verify-sa", namespace = _namespace}
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "v1"
                            kind = "ServiceAccount"
                            metadata = {name = "e2e-substrate-verify", namespace = "default"}
                        }
                        providerConfigRef = {name = _test_name, kind = "ProviderConfig"}
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {name = "e2e-verify-rbac", namespace = _namespace}
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "rbac.authorization.k8s.io/v1"
                            kind = "ClusterRoleBinding"
                            metadata.name = "e2e-substrate-verify"
                            roleRef = {apiGroup = "rbac.authorization.k8s.io", kind = "ClusterRole", name = "cluster-admin"}
                            subjects = [{kind = "ServiceAccount", name = "e2e-substrate-verify", namespace = "default"}]
                        }
                        providerConfigRef = {name = _test_name, kind = "ProviderConfig"}
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {name = "e2e-verify-job", namespace = _namespace}
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "batch/v1"
                            kind = "Job"
                            metadata = {name = "e2e-substrate-verify", namespace = "default"}
                            spec = {
                                backoffLimit = 0
                                activeDeadlineSeconds = 4500
                                template.spec = {
                                    restartPolicy = "Never"
                                    serviceAccountName = "e2e-substrate-verify"
                                    containers = [{
                                        name = "verify"
                                        image = "docker.io/alpine/k8s:1.33.4"
                                        command = ["/bin/sh", "-c", "apk add --no-cache curl >/dev/null; /bin/sh /scripts/verify.sh > /tmp/verify.log 2>&1; rc=$?; cat /tmp/verify.log; kubectl -n default create configmap e2e-verify-result --from-file=verify.log=/tmp/verify.log --dry-run=client -o yaml | kubectl apply -f - || true; exit $rc"]
                                        volumeMounts = [{name = "scripts", mountPath = "/scripts"}]
                                    }]
                                    volumes = [{name = "scripts", configMap = {name = "e2e-substrate-verify", defaultMode = 493}}]
                                }
                            }
                        }
                        providerConfigRef = {name = _test_name, kind = "ProviderConfig"}
                        readiness = {
                            policy = "DeriveFromCelQuery"
                            celQuery = "has(object.status.succeeded) && object.status.succeeded > 0"
                        }
                    }
                }
            ]
        }
    }
]

items = _items
