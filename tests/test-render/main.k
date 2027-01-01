import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1

_items = [
    metav1alpha1.CompositionTest {
        metadata.name = "minimal-renders-substrate-without-kagent"
        spec = {
            compositionPath = "apis/agentsubstratestacks/composition.yaml"
            xrdPath = "apis/agentsubstratestacks/definition.yaml"
            timeoutSeconds = 120
            validate = False
            xr = {
                apiVersion = "hops.ops.com.ai/v1alpha1"
                kind = "AgentSubstrateStack"
                metadata.name = "test"
                spec = {
                    clusterName = "my-cluster"
                    snapshotStorage.region = "us-east-2"
                }
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "test-pool-gvisor"
                    spec.forProvider.manifest.spec.replicas = 1
                    spec.forProvider.manifest.spec.template.nodeSelector = {"gvisor.hops.ops.com.ai/enabled" = "true"}
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "test-pool-microvm"
                    spec.forProvider.manifest.spec.sandboxClasses = [{name = "microvm"}]
                }
                {
                    apiVersion = "hops.ops.com.ai/v1alpha1"
                    kind = "PSQLCluster"
                    metadata.name = "test-pg"
                    spec.targetNamespace = "ate-system"
                    spec.storage.class = "psql"
                    spec.cnpg.values.enableSuperuserAccess = True
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "test-substrate-deployment-ate-idp-server"
                    spec.forProvider.manifest.spec.template.spec.containers = [{
                        name = "ate-idp-server"
                        args = [
                            "--actor-id-jwt-pool=/run/actor-id-jwt-pool/pool.json"
                            "--server-cred-bundle=/run/servicedns.podcert.ate.dev/credential-bundle.pem"
                            "--issuer=https://idp.ate-system.svc"
                        ]
                    }]
                }
            ]
        }
    }
    metav1alpha1.CompositionTest {
        metadata.name = "kagent-overlay-renders-chart"
        spec = {
            compositionPath = "apis/agentsubstratestacks/composition.yaml"
            xrdPath = "apis/agentsubstratestacks/definition.yaml"
            timeoutSeconds = 120
            validate = False
            xr = {
                apiVersion = "hops.ops.com.ai/v1alpha1"
                kind = "AgentSubstrateStack"
                metadata.name = "test"
                spec = {
                    clusterName = "my-cluster"
                    snapshotStorage.region = "us-east-2"
                    kagent = {
                        enabled = True
                        chartVersion = "1.1.1"
                    }
                }
            }
            assertResources = [
                {
                    apiVersion = "helm.m.crossplane.io/v1beta1"
                    kind = "Release"
                    metadata.name = "test-kagent"
                    spec.forProvider.chart = {
                        name = "kagent"
                        repository = "oci://ghcr.io/kagent-dev/kagent/helm"
                        version = "1.1.1"
                    }
                }
            ]
        }
    }
]

items = _items
