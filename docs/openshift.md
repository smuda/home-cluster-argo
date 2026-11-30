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
| `openshift-ai-nvidia-gpu-operator` (+ config)    | Idle NVIDIA GPU Operator (OCP only); see gpu.md below. |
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
and `okd-openshift-ai-config`) use the
Argo CD project `openshift-ai`
(`okd/_start/templates/openshift-ai-appProject.yaml`) because the `okd`
project allows only `openshift-*` and `okd-*` namespaces. The project
is rendered when any OpenShift AI flag is on. The config Application is
the first to set `syncPolicy.retry` (CRDs do not exist on a first
sync) and has a `config.use` sub-flag, gated on the parent `use`.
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

## Removing Open Data Hub from OCP

Open Data Hub (ODH) is off on every cluster type, because the
community operator must not coexist with OpenShift AI on OCP (#117).
Turning the flag off is not enough on a cluster that already ran it:
OLM leaves the CSV and the CRDs behind when a Subscription is deleted,
and Argo CD does not delete a namespace it created with
`CreateNamespace=true`. The manual steps below are run once per
cluster by a human cluster-admin, not by an agent. Do these steps in
order:

0. Before the flip, run these read-only checks. Step 1 prunes the
   Subscription, so its status is gone afterwards:

   ```shell
   oc get sub opendatahub-operator -n openshift-open-data-hub-operators \
     -o jsonpath='{.status.installedCSV}{"\n"}'
   oc get csv opendatahub-operator.v1.5.0 -n openshift-open-data-hub-operators \
     -o jsonpath='{range .spec.customresourcedefinitions.owned[*]}{.name}{"\n"}{end}'
   oc get kfdef,odhdashboardconfig,odhapplication,odhdocument,odhquickstart -A
   ```

   Expected: the installed CSV is `opendatahub-operator.v1.5.0` (the
   Subscription pins it with `startingCSV`); it owns exactly the five
   CRDs listed in step 2; the last command prints "No resources
   found". If the CSV or CRD list differs, adjust step 2 to match. If
   any custom resource exists, delete it while the operator still
   runs, because its finalizer is not processed once the operator is
   gone and the CRD and namespace deletes would hang.

1. Flip the flag (done in git). Argo CD prunes the
   `okd-open-data-hub-operator` Application with its Subscription
   `opendatahub-operator`, OperatorGroup `opendatahub-operator` and
   ImageTagMirrorSet `kubebuilder-kube-rbac-proxy`. Removing the
   ImageTagMirrorSet rolls a MachineConfig update (one reboot per
   node). Watch until each pool has gone through UPDATING=True and is
   back at UPDATED=True, UPDATING=False, DEGRADED=False with all
   machines updated. Do not use `oc wait`, which can return before the
   Machine Config Operator starts the rollout:

   ```shell
   oc get mcp -w
   ```

2. Delete the leftovers by hand. This one-off manual deletion is a
   documented exception to the "GitOps, not kubectl" working rule in
   `CLAUDE.md`.

   Never run this step once OpenShift AI is installed. Its dashboard
   uses some of the same CRD names (`odhapplications`,
   `odhdocuments`, `odhquickstarts`, `odhdashboardconfigs`), so
   deleting them would delete OpenShift AI's resources. Run this
   pre-check right before the deletes, in this order:

   ```shell
   oc whoami --show-server
   oc get crd -l operators.coreos.com/opendatahub-operator.openshift-open-data-hub-operators
   oc get csv -A | grep rhods-operator
   ```

   Expected: the first prints the API URL of the OCP cluster you mean
   to clean up. The second is the positive control: it lists exactly
   the five CRDs below, which proves the login and context work, so
   an empty result from the third means something. The third prints
   nothing. If any of these commands prints an error, stop; an empty
   grep only counts after the first two succeeded. Then delete:

   ```shell
   oc delete csv opendatahub-operator.v1.5.0 -n openshift-open-data-hub-operators
   oc delete crd kfdefs.kfdef.apps.kubeflow.org \
     odhapplications.dashboard.opendatahub.io \
     odhdashboardconfigs.opendatahub.io \
     odhdocuments.dashboard.opendatahub.io \
     odhquickstarts.console.openshift.io
   oc delete namespace openshift-open-data-hub-operators
   ```

   Delete only the ODH CSV: `oc get csv` in that namespace also lists
   copied CSVs of other operators, which must stay, so never use
   `oc delete csv --all` there. Deleting a CRD deletes every custom
   resource of that kind.
3. Only then set `openshiftAi.use: true` in `values-ocp.yaml` and let
   `okd-openshift-ai` sync.

   Gate: on a cluster that ran ODH, the step 1 sync must not also
   install OpenShift AI, because the CRD names overlap. Run step 0
   first. Then let step 1 sync with `openshiftAi.use: false` in
   `values-ocp.yaml`, so it prunes the ODH Application without
   installing OpenShift AI. Run step 2, and only then set
   `openshiftAi.use: true` (step 3).

   `values-ocp.yaml` is shared by every OCP cluster that tracks the
   same revision. Once `openshiftAi.use: true` is on the branch a
   cluster tracks, point that cluster at a revision that has it false
   (or pause its auto-sync) for steps 1 and 2. Never set it false on a
   revision that a cluster running OpenShift AI tracks: the prune
   cascades and removes OpenShift AI there.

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
