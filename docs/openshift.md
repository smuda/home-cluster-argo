# OpenShift (OKD and OCP) specifics

OKD (community) and OCP (Red Hat) are the two OpenShift flavours this
repo supports. They share the `okd/` layer and differ only by value
file (`values-okd.yaml` vs `values-ocp.yaml`). Both set `okd.use=true`
and `openshiftGitOpsOperator.use=true` in the root chart.

## Bootstrap differs from kind

On kind, `hack/run-in-kind.sh` installs the upstream Argo CD Helm chart
directly. On OpenShift, Argo CD comes from the **OpenShift GitOps
Operator** instead:

- `_start/templates/openshift/openshift-gitops-operator.yaml` creates an
  Application pointing at `okd/openshift-gitops-operator/` (operator
  `Subscription` + `OperatorGroup`).
- `okd/openshift-gitops/` then configures the resulting Argo CD
  instance (the `ArgoCD` CR, RBAC cluster roles/bindings, rollout
  manager).
- The root Application itself is applied into the OpenShift GitOps
  namespace to start the app-of-apps chain.

## The `okd/` layer

`okd/_start/` fans out to OpenShift-only components, each gated by a
`use` flag in `okd/_start/values.yaml`:

| Component                                        | Purpose                                                |
| ------------------------------------------------ | ------------------------------------------------------ |
| `openshift-gitops-operator`                      | Installs Argo CD via OLM.                              |
| `operator-catalog-sources`                       | Extra OLM catalog sources.                             |
| `compliance-operator` (+ config)                 | CIS/compliance scanning.                               |
| `csr-auto-approver`                              | Auto-approves kubelet serving CSRs.                    |
| `keda` (+ config)                                | Event-driven autoscaling.                              |
| `machine-configs` / `machine-pre-configs`        | Node-level `MachineConfig`s.                           |
| `open-data-hub-operator`                         | Community ODH operator; off everywhere.                |
| `openshift-ai` (+ config)                        | Red Hat OpenShift AI 3.5 (OCP only).                   |
| `openshift-vertical-pod-autoscaler`              | VPA operator.                                          |
| `openshift-ai-node-feature-discovery` (+ config) | NFD operator and CR (OCP only); see the NFD doc below. |
| `openshift-ai-nvidia-gpu-operator` (+ config)    | NVIDIA GPU Operator (OCP only); see gpu.md below.      |
| `openshift-ai-inference`                         | Granite model on vLLM with a smoke check (OCP only).   |
| `patch-operator`                                 | Applies post-install patches to cluster objects.       |
| `garbage-collector`                              | Cleans up orphaned resources.                          |

Components are configured through OLM `Subscription`/`OperatorGroup`
resources and operator-specific CRs, rather than plain Deployments.

The OpenShift AI docs referenced above:

- NFD: [node-feature-discovery.md](../okd/openshift-ai/docs/node-feature-discovery.md)
- GPU operator: [gpu.md](../okd/openshift-ai/docs/gpu.md)
- Inference: [inference.md](../okd/openshift-ai/docs/inference.md)

### OpenShift AI

`openshiftAi` is on in `okd/_start/values-ocp.yaml` only, as are the
NFD, GPU operator and inference flags. Its seven Applications (see the
table in `okd/openshift-ai/README.md`, for example `okd-openshift-ai`
and `okd-openshift-ai-config`) use the Argo CD project `openshift-ai`
(`okd/_start/templates/openshift-ai-appProject.yaml`) because the `okd`
project allows only `openshift-*` and `okd-*` namespaces. The project
is rendered when any OpenShift AI flag is on. Each `-config`
Application sets `syncPolicy.retry` (CRDs do not exist on a first
sync) and follows its parent's `use`. The DataScienceCluster,
DSCInitialization, Auth and ClusterPolicy carry
`Prune=false,Delete=false`: turning the parent `use` off leaves them in
the cluster, and removing them is a manual `oc delete`. Delete the
DataScienceCluster and DSCInitialization (or the operator) before
Auth: while the operator runs, deleting Auth makes it recreate an
open Auth (`allowedGroups: [system:authenticated]`;
`okd/openshift-ai/README.md`, Auth).
Settings and reasons: `okd/openshift-ai/README.md`.

## SCC and Pod Security

OpenShift runs its own **Security Context Constraints (SCC)** and
assigns container UIDs from a namespace range. Consequences for charts:

- `values-okd.yaml` / `values-ocp.yaml` frequently **remove**
  `securityContext`, `runAsUser`, and `fsGroup` that are mandatory on
  kind/k8s, letting OpenShift inject them. (See the README note: "OKD
  manages a lot of that stuff itself.")
- Pod Security Standard levels still apply via
  `managedNamespaceMetadata`. When an upstream operator can't meet
  `restricted` (e.g. it omits a `seccompProfile`), the namespace is set
  `privileged` **and** the SCC label-sync is disabled so OpenShift
  doesn't overwrite the level. The Open Data Hub operator in
  `okd/_start/values.yaml` is the documented example of this.
- Trivy's CIS node-collector is another case. The operator launches a
  Job that needs `hostPID`, read-only control-plane `hostPath` mounts,
  and the `RuntimeDefault` seccomp profile, which `restricted` forbids.
  On OpenShift the `addon-trivy` namespace runs `privileged` PSS
  (`trivy.podSecurityLevel` in `cluster-addons/_start/values-okd.yaml`
  / `values-ocp.yaml`) and the `trivy-operator` SA is bound to the
  `privileged` SCC (`createSccBinding: true`, rendered by
  `cluster-addons/trivy-operator/templates/scc-binding.yaml`). The
  tighter `hostaccess` SCC was tried first but its `seccompProfiles`
  list is empty, so it rejects the collector's seccomp profile
  ("seccomp may not be set"); `privileged` is the only built-in SCC
  that allows `hostPID` + `hostPath` + seccomp together. A custom SCC
  could be tighter if it proves worth the upkeep. The operator and
  server pods still get `restricted-v2` because SCC selection prefers
  the strictest match. Without this the Job retries forever and floods
  the controller-manager logs.

  Two costs to keep in mind. First, the same `trivy-operator` SA runs
  the operator itself, so a compromise of that long-lived pod now also
  gains control-plane-node file read (`/var/lib/etcd`,
  `/etc/kubernetes`, ...) via the host mounts, plus everything the
  `privileged` SCC permits. Treat that pod as a high-value target.
  Second, on OpenShift the SCC is the real gate, so moving the
  namespace to `privileged` PSS is acceptable here; do not copy this
  PSS bump to plain k8s clusters, where PSS is the only gate and SCC
  does not exist.

## Monitoring

OpenShift ships cluster monitoring (Prometheus/Thanos), so the
Grafana addon on OKD points its datasource at the in-cluster **Thanos
querier** through an OAuth proxy, rather than running a standalone
Prometheus (see `cluster-addons/grafana-operator/templates/okd/`). This
is a good example of a chart behaving very differently per cluster
type, driven entirely by `values-okd.yaml`.

## Local note

There is no fully local OpenShift flow in this repo; kind is the local
target. OKD/OCP value files are exercised on real clusters. When
changing OpenShift-only resources, lint with `helm lint` and review the
rendered output with `helm template -f <chart>/values-okd.yaml`.
