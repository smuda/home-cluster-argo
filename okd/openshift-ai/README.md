# OpenShift AI (OCP only)

Red Hat OpenShift AI 3.5 for model inference. Argo CD installs the
operator from `okd/openshift-ai/` and Git owns the platform custom
resources in `okd/openshift-ai-config/`. This README is the index and
documents the platform. Other topics get their own file in `docs/`
next to this README and are linked from the index below.

## Index

- Platform (this file): operator, namespace, DSCInitialization,
  DataScienceCluster, GatewayConfig, Auth, OdhDashboardConfig.
- [Node Feature Discovery](docs/node-feature-discovery.md): NFD
  operator and instance, labels GPU nodes.
- [Health checks](docs/health-checks.md): Argo CD health checks for
  DataScienceCluster, GatewayConfig and DSCInitialization.
- [Inference](docs/inference.md): Granite on CPU behind an
  authenticated Route (chart `okd/openshift-ai-inference`). A smoke
  check runs on every sync of the inference Application.
- [NVIDIA GPU Operator](docs/gpu.md): GPU Operator and ClusterPolicy,
  what runs on GPU nodes, health check, RTX 4090 support.
- [First-install checklist](docs/checklist.md): 17 checks, each with
  its command and expected result, that verify on the cluster what
  reading the sources could not.

## Where it runs

Only on OCP. `openshiftAi.use` is `false` in
`okd/_start/values.yaml` and `true` only in
`okd/_start/values-ocp.yaml`. OKD and hcp do not install it: OKD has no
Red Hat catalog, and `values-hcp.yaml` does not turn it on. Do not run
it beside the community Open Data Hub operator.

Sources are Red Hat's own chart and the operator code at the rhoai-3.5
branch, pinned to these commits. The tables below cite them as
"chart" (odh-gitops), "operator" and "dashboard" (odh-dashboard):

- chart: https://github.com/red-hat-data-services/odh-gitops/tree/679eaa9941cee7516f3b80f56236714219015538/charts/rhai-on-openshift-chart
- operator: https://github.com/opendatahub-io/opendatahub-operator/tree/c8ffd8dc10249bafc61ec412d730c422ed9d1ae6
- dashboard: https://github.com/red-hat-data-services/odh-dashboard/tree/f2f6befff7e281b25404cfe26ab18cbfa94e530a
- model controller: https://github.com/red-hat-data-services/odh-model-controller/tree/5477557ac64dc0bfd0c2ca833e5bd874978ff8a5

## Applications

| Application                                    | Wave | Chart                                           | Namespace                  |
| ---------------------------------------------- | ---- | ----------------------------------------------- | -------------------------- |
| okd-openshift-ai                               | 0    | okd/openshift-ai/                               | redhat-ods-operator        |
| okd-openshift-ai-config                        | 10   | okd/openshift-ai-config/                        | redhat-ods-operator        |
| okd-openshift-ai-node-feature-discovery        | 0    | okd/openshift-ai-node-feature-discovery/        | openshift-nfd              |
| okd-openshift-ai-node-feature-discovery-config | 10   | okd/openshift-ai-node-feature-discovery-config/ | openshift-nfd              |
| okd-openshift-ai-nvidia-gpu-operator           | 0    | okd/openshift-ai-nvidia-gpu-operator/           | nvidia-gpu-operator        |
| okd-openshift-ai-nvidia-gpu-operator-config    | 11   | okd/openshift-ai-nvidia-gpu-operator-config/    | nvidia-gpu-operator        |
| okd-openshift-ai-inference                     | 20   | okd/openshift-ai-inference/                     | okd-openshift-ai-inference |

All seven use the Argo CD project `openshift-ai`
(`okd/_start/templates/openshift-ai-appProject.yaml`), not `okd`. The
`okd` project only allows `openshift-*` and `okd-*` namespaces, and
`redhat-ods-operator` matches neither. The project is rendered when
any of `openshiftAi`, `openshiftAiNodeFeatureDiscovery`,
`openshiftAiNvidiaGpuOperator` or `openshiftAiInference` has
`use: true`. The project lists its repos, namespaces and kinds
explicitly, with no wildcards.

| Field                      | Value                                                                                                                                                                                                                                                              | What and why                                                                                                                                                                                                            |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| sourceRepos                | https://github.com/smuda/home-cluster-argo.git                                                                                                                                                                                                                     | Only this repo, not `*`, so the project cannot deploy from elsewhere.                                                                                                                                                   |
| destinations[].server      | https://kubernetes.default.svc                                                                                                                                                                                                                                     | The local cluster only, not `*`.                                                                                                                                                                                        |
| destinations[].namespace   | redhat-ods-operator, redhat-ods-applications, openshift-nfd, okd-openshift-ai-inference, nvidia-gpu-operator                                                                                                                                                       | Exact names, no wildcards.                                                                                                                                                                                              |
| clusterResourceWhitelist   | Namespace, DSCInitialization, DataScienceCluster, GatewayConfig, Auth, ClusterPolicy (nvidia.com)                                                                                                                                                                  | Explicit cluster-scoped kinds the charts render, not `*`. Namespace is there because `CreateNamespace=true` with `managedNamespaceMetadata` syncs the namespace as a resource, and Argo CD checks it against this list. |
| namespaceResourceWhitelist | Subscription, OperatorGroup (operators.coreos.com), OdhDashboardConfig (opendatahub.io), NodeFeatureDiscovery (nfd.openshift.io), PrometheusRule (monitoring.coreos.com), plus the inference kinds in docs/inference.md, including Job (batch) for the smoke check | Exactly the namespaced kinds the charts render.                                                                                                                                                                         |

The kind allowlists apply to every destination in the project, not per
namespace, so the project may sync any listed kind into any listed
namespace (for example a RoleBinding into openshift-nfd, or the
Subscription, OperatorGroup and NodeFeatureDiscovery kinds into
okd-openshift-ai-inference). The GPU charts add only Subscription and
OperatorGroup into namespaces; ClusterPolicy is cluster-scoped. Job is
a workload kind, so a Job synced into any destination runs code as any
ServiceAccount there, including the privileged nvidia-gpu-operator
namespace. The project accepts only this repository, so only a change
in Git can do that.

Flags in `okd/_start/values.yaml`:

| Key                          | Value               | What and why                                            |
| ---------------------------- | ------------------- | ------------------------------------------------------- |
| openshiftAi.use              | false (true on OCP) | Installs the operator. Off in base so only OCP gets it. |
| openshiftAi.namespace        | redhat-ods-operator | The operator's suggested namespace (CSV annotation).    |
| openshiftAi.podSecurityLevel | restricted          | Operator pods meet restricted; least privilege.         |

## Operator (okd/openshift-ai)

| Setting                       | Value                             | What and why                                                                                                                                                                                                  |
| ----------------------------- | --------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Subscription name             | rhods-operator                    | The OLM package. Source redhat-operators.                                                                                                                                                                     |
| channel                       | eus-3.5                           | 3.x EUS line, full support to 2027-03-29, supports OCP 4.22. Exists in the cluster catalog (rhods-operator.3.5.4).                                                                                            |
| installPlanApproval           | Automatic                         | Operator updates install without approval.                                                                                                                                                                    |
| startingCSV                   | not set                           | See below.                                                                                                                                                                                                    |
| config.env DISABLE_DSC_CONFIG | "true"                            | The operator ships "false" and creates its own default-dsci with monitoring Managed. Any value except "false" stops that, so Git owns DSCI. Code: pkg/operatorconfig/operator-config.go in the operator repo. |
| OperatorGroup                 | no targetNamespaces               | The CSV supports only AllNamespaces.                                                                                                                                                                          |
| Namespace labels              | restricted x3, label-sync "false" | enforce, audit, warn all restricted. `security.openshift.io/scc.podSecurityLabelSync: "false"` stops OpenShift recomputing the levels (same pattern as the ODH template).                                     |

Sources for this table: the chart's `templates/operator/` (Subscription,
OperatorGroup, namespace) and the operator's
`pkg/operatorconfig/operator-config.go` and
`config/rhoai/manager/manager.yaml` (DISABLE_DSC_CONFIG).

The Pod Security labels are only applied when
`argo.common.enableLabelManagement` is true, which it is in the base
`okd/_start/values.yaml`. With it off, the namespace gets no labels from
Argo CD.

startingCSV is not set. A pinned CSV goes stale and adds upgrade hops
through the EUS channel. Once the catalog prunes it, a fresh bootstrap
cannot resolve the Subscription. Without a pin OLM installs the channel
head. Dependabot cannot update Subscriptions, so an EUS bump (for
example eus-3.5 to the next EUS channel) is a manual edit of `channel`.

## Platform CRs (okd/openshift-ai-config)

Every CR sits behind
`.Capabilities.APIVersions.Has "<group>/<version>/<Kind>"`, as in the
`okd/config` chart. Argo CD supplies the live API list when
it renders, so the CRs appear once the operator has registered its
CRDs. Locally `helm template` renders none; pass `--api-versions` to
inspect them.

Because of the guard, a CR whose CRD is missing does not render, so it
cannot fail the sync. The Application still retries up to 10 times
(30s, doubling, capped at 5m) to cover failures that do happen, for
example the OdhDashboardConfig target namespace
`redhat-ods-applications` not yet created by the operator. Template
comment in `okd/_start/templates/openshift-ai-config.yaml`.

DSCInitialization, DataScienceCluster and Auth carry
`argocd.argoproj.io/sync-options: Prune=false,Delete=false`, as does
the ClusterPolicy in `okd/openshift-ai-nvidia-gpu-operator-config`:

| Setting      | Value                    | What and why                                                                                                                                                   |
| ------------ | ------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| sync-options | Prune=false,Delete=false | Argo CD never prunes or deletes these objects. A CR that stops rendering, or a deleted Application, must not delete the platform or reopen Auth to every user. |

Turning a parent `use` flag off therefore removes the Application but
leaves its CRs in the cluster. Removing them is a manual
`oc delete`: DataScienceCluster `default-dsc`, DSCInitialization
`default-dsci`, Auth `auth` and ClusterPolicy `gpu-cluster-policy`.
The order matters: delete the DataScienceCluster and
DSCInitialization (or the operator) before Auth. While the operator
runs, deleting Auth makes its DSCI controller recreate an open Auth
(`allowedGroups: [system:authenticated]`, see Auth below).

DSCInitialization default-dsci (dscinitialization.opendatahub.io/v2):

| Setting                         | Value                   | What and why                                                                          |
| ------------------------------- | ----------------------- | ------------------------------------------------------------------------------------- |
| applicationsNamespace           | redhat-ods-applications | Operator default; immutable once set. One values key, shared with OdhDashboardConfig. |
| monitoring.managementState      | Removed                 | No monitoring stack; saves pods and the monitoring namespace.                         |
| monitoring.namespace            | redhat-ods-monitoring   | Written out; it is the default.                                                       |
| trustedCABundle.managementState | Removed                 | Managed makes the operator write a ConfigMap into every namespace.                    |
| trustedCABundle.customCABundle  | ""                      | Required in the written form: the JSON tag has no omitempty.                          |

Sources: the operator's
`api/dscinitialization/v2/dscinitialization_types.rhoai.go` and the
chart's `templates/` DSCI.

With trustedCABundle Removed, the operator distributes no custom or
proxy CA. Do not disable TLS verification to work around a missing CA.

DataScienceCluster default-dsc (datasciencecluster.opendatahub.io/v2):

| Setting                                            | Value   | What and why                                                                                                                                                                                                                                                                                                   |
| -------------------------------------------------- | ------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| kserve                                             | Managed | Model serving.                                                                                                                                                                                                                                                                                                 |
| kserve.rawDeploymentServiceConfig                  | Headed  | Only gives the predictor Service a ClusterIP. The 8443 kube-rbac-proxy port swap, the reencrypt Route and the auth-delegator binding come from the per-InferenceService annotation `security.opendatahub.io/enable-auth: "true"`, which every InferenceService must carry.                                     |
| kserve.nim, wva, modelCache                        | Removed | Defaults are Managed for nim; wva and modelCache default Removed, written out.                                                                                                                                                                                                                                 |
| kserve oauthProxy                                  | omitted | See shipped defaults below.                                                                                                                                                                                                                                                                                    |
| kserve modelsAsService, enableLLMInferenceService* | omitted | Deprecated or not used (RawDeployment InferenceService only).                                                                                                                                                                                                                                                  |
| dashboard                                          | Managed | The OpenShift AI dashboard.                                                                                                                                                                                                                                                                                    |
| the other 15 components                            | Removed | Explicit so a new default does not turn one on. Each has its own key under `components` in the chart values: workbenches, aipipelines, kueue, ray, trustyai, modelregistry, trainingoperator, feastoperator, llamastackoperator, ogx, mlflowoperator, trainer, sparkoperator, aigateway, mcplifecycleoperator. |

codeflare and modelmeshserving exist only in DSC v1, so they are not
emitted.

Sources: the operator's `api/datasciencecluster/v2/` and
`api/components/v1alpha1/kserve_types.go`; the per-InferenceService
annotation is in odh-model-controller
(`internal/controller/serving/reconcilers/`, kserve raw route,
clusterrolebinding and service reconcilers).

GatewayConfig default-gateway
(services.platform.opendatahub.io/v1alpha1; the name must be
default-gateway):

| Setting          | Value                   | What and why                                                                   |
| ---------------- | ----------------------- | ------------------------------------------------------------------------------ |
| ingressMode      | OcpRoute                | No CRD default; the operator writes back a detected value if empty, so set it. |
| certificate.type | OpenshiftDefaultIngress | Reuse the cluster ingress certificate.                                         |
| cookie.expire    | 24h0m0s                 | Default, in the form the API server stores.                                    |
| cookie.refresh   | 1h0m0s                  | Default, same.                                                                 |
| authProxyTimeout | 5s                      | Default; no CRD default, so written out.                                       |

The dashboard is served at `rh-ai.<apps domain>` through this gateway.

Source: the operator's `api/services/v1alpha1/gateway_types.go`.

Auth auth (services.platform.opendatahub.io/v1alpha1, cluster scoped):

| Setting       | Value                   | What and why                                                                                                                                                                                                                                                                                                                   |
| ------------- | ----------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| metadata.name | auth                    | The CRD rejects any other name (CEL rule `self.metadata.name == 'auth'`).                                                                                                                                                                                                                                                      |
| adminGroups   | [github-cluster-admins] | Dashboard and platform admins. Group defined in `cluster-admins/templates/custom-cluster-admin.yaml`. The CRD rejects an empty list, `system:authenticated` and empty strings.                                                                                                                                                 |
| allowedGroups | [github-cluster-admins] | Who may use the dashboard only. Inference access is RBAC `get` on the InferenceService, checked by kube-rbac-proxy (SubjectAccessReview), plus the per-InferenceService annotation `security.opendatahub.io/enable-auth: "true"`. Values `auth.adminGroups` and `auth.allowedGroups` in `okd/openshift-ai-config/values.yaml`. |

Git owns Auth. The operator's default is
`rhods-admins` for admins and `system:authenticated` for allowed, which
would let every logged-in user in. The operator only creates Auth when
it does not exist (`CreateAuth` does a Get, then a Create, and never
updates), so it does not write the default back over the Git version.
Argo CD adopts the operator-created object and applies the Git values.
Auth has sync-wave -1, before the other CRs (wave 0), so Git's Auth
exists before the operator reconciles DSCInitialization on first
install. The operator still creates an empty `rhods-admins` Group; it
is unbound once Git owns Auth.

If Auth is deleted, the operator's DSCI controller watches Auth
(`watchAuthResource`) and `CreateAuth` recreates its default
(`adminGroups: [rhods-admins]`,
`allowedGroups: [system:authenticated]`), which lets every logged-in
user into the dashboard until Argo CD applies Git's Auth again. Auth
has `Prune=false,Delete=false`, so Argo CD never deletes it, and
deleting the `okd-openshift-ai-config` Application leaves Git's Auth in
place.
Sources: the operator's `api/services/v1alpha1/auth_types.go` and
`internal/controller/dscinitialization/` (`auth.go`,
`dscinitialization_controller.go`).

OdhDashboardConfig odh-dashboard-config (opendatahub.io/v1alpha, in
redhat-ods-applications, namespaced):

| Setting                           | Value   | What and why                                           |
| --------------------------------- | ------- | ------------------------------------------------------ |
| dashboardConfig.disableTracking   | true    | No usage analytics or telemetry.                       |
| notebookController.enabled        | false   | Workbenches are Removed; the only required key.        |
| annotation opendatahub.io/managed | "false" | As in the shipped CR, so the operator leaves it alone. |

Sources: dashboard `manifests/rhoai/odhdashboardconfig/` and the
operator `api/` types, both at rhoai-3.5 (links above).

## Costs and behaviour to know

- Dashboard: 2 pods, 250m CPU and 768Mi memory requested each. Six
  module pods add about 0.3 CPU and 768Mi.
- Model metrics come from user-workload monitoring: it scrapes vLLM
  through the ServiceMonitor `<isvc>-metrics` that KServe creates,
  and the dashboard reads them from the cluster Thanos querier. The
  DSCInitialization monitoring is Removed, so OpenShift AI's own
  observability stack is not deployed. The predictor sets limits,
  which the CPU and memory graphs need.
- The inference chart renders a PrometheusRule with four alerts
  (target down, queued requests, KV cache usage, time to first
  token); see `docs/inference.md`.
- The operator owns `redhat-ods-applications` and resets its Pod
  Security enforce label to `baseline` on every reconcile. Git does not
  manage that namespace, so do not fight it.
- `oauthProxy` is omitted, so the shipped defaults apply: requests
  100m CPU and 64Mi, limits 200m and 128Mi.
- Argo CD permissions: the ClusterRole
  `okd/openshift-gitops/clusterrole-openshift-gitops-openshift-gitops-argocd-application-controller.yaml`
  (rule "OpenShift AI") lists extra groups beyond the OpenShift GitOps
  operator's defaults: the four opendatahub groups
  (datasciencecluster.opendatahub.io, dscinitialization.opendatahub.io,
  opendatahub.io, services.platform.opendatahub.io), nfd.openshift.io,
  nvidia.com and serving.kserve.io. Never widen it to a wildcard.
