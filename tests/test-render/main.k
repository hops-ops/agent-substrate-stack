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
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "test-kata-seed"
                    spec.forProvider.manifest.spec.replicas = 1
                    spec.forProvider.manifest.spec.template.spec.priorityClassName = "test-kata-seed"
                    spec.forProvider.manifest.spec.template.spec.nodeSelector = {"kata.hops.ops.com.ai/enabled" = "true"}
                }
                {
                    apiVersion = "protection.crossplane.io/v1beta1"
                    kind = "Usage"
                    metadata.name = "test-delete-gvisor-pool-before-workerpool-crd"
                    spec.by.resourceRef.name = "test-pool-gvisor"
                    spec.of.resourceRef.name = "test-substrate-customresourcedefinition-workerpools.ate.dev"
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
                    metadata.name = "test-substrate-deployment-ate-api-server"
                    spec.forProvider.manifest.spec.template.spec.containers = [{
                        name = "ate-api-server"
                        args = [
                            "--grpc-server-cred-bundle=/run/servicedns.podcert.ate.dev/credential-bundle.pem"
                            "--config-file=/run/apiconfig.ate.dev/apiconfig.textproto"
                            "--authentication-config=/etc/ateapi/authentication/authentication.yaml"
                            "--postgres-read-write-connection-string=@env"
                            "--postgres-owner-connection-string=@env"
                            "--postgres-read-write-role=@env"
                            "--postgres-owner-role=@env"
                            "--postgres-schema=@env"
                            "--actor-id-jwt-pool=/run/actor-id-jwt-pool/pool.json"
                            "--actor-jwt-issuer=@env"
                            "--actor-id-ca-pool=/run/actor-id-ca-pool/pool.json"
                            "--atelet-client-cred-bundle=/run/podidentity.podcert.ate.dev/credential-bundle.pem"
                            "--pod-identity-ca-certs=/run/podidentity.podcert.ate.dev/trust-bundle.pem"
                            "--default-egress-gateway-address=atenet-egress.ate-system.svc:443"
                            "--drain-delay=13s"
                            "--drain-timeout=15s"
                            "--objectstore-plugin-socket=/run/objectstore-plugin/control.sock"
                            "--snapshot-location=@env"
                            "--authz-bootstrap-owners=system:serviceaccount:ate-system:ate-client"
                        ]
                    }]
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
