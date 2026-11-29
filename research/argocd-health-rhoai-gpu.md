# Argo CD health for RHOAI and GPU CRs

Research for issue #127. Question: what health assessment does the
Argo CD shipped by Red Hat OpenShift GitOps (current for OCP 4.22)
have built in for `nvidia.com/ClusterPolicy`,
`datasciencecluster.opendatahub.io/DataScienceCluster` and
`serving.kserve.io/InferenceService`? For kinds without one, which
status fields should a Lua check read? And how are custom checks
declared through the `ArgoCD` CR?

Researched 2026-11-29. Every claim carries a source in brackets; the
numbered list is at the end. "Inference" marks a conclusion drawn
from sources rather than stated by them. "Unverified" marks a claim
that could not be checked against a primary source.

docs.redhat.com returned HTTP 403 to the fetch tool, so Red Hat
GitOps facts come from the gitops-operator source, a Red Hat
Developers blog post, and search-result snippets, as noted per claim.
Read-only cluster queries were not possible in this session, so the
installed CSV and the live `argocd-cm` were not inspected.

## Summary

- OpenShift GitOps 1.22 is the newest release line and ships
  Argo CD 3.5. Its `v1.22` source branch pins
  `github.com/argoproj/argo-cd/v3 v3.5.7`. The exact Argo CD patch in
  the shipped 1.22.z image is unverified. [1][2][3]
- Built-in checks at argo-cd `v3.5.7` (unchanged on `master`):
  `serving.kserve.io/InferenceService` has one; `nvidia.com` and
  `datasciencecluster.opendatahub.io` have none, and no built-in
  wildcard check matches them. [4][5][6]
- Without a check, health is nil and the resource is skipped in app
  health aggregation, so `ClusterPolicy` and `DataScienceCluster`
  never make an Application Progressing or Degraded today. [7][8]
- Declare checks with `spec.resourceHealthChecks` (`group`, `kind`,
  `check`) on `argoproj.io/v1beta1`. The operator writes each entry to
  `argocd-cm` as `resource.customizations.health.<group>_<kind>`.
  `resourceCustomizations` exists only in `v1alpha1` and is
  unsupported from argocd-operator v0.8.0. [9][10][11]
- OpenShift GitOps adds no default health checks: the default
  `openshift-gitops` CR it builds sets `resourceExclusions` but no
  `resourceHealthChecks`. [12]
- Status to read: ClusterPolicy `status.state`
  (`ready`/`notReady`/`ignored`) plus `Ready`/`Error` conditions; DSC
  `status.phase` (`Ready`/`Not Ready`) and the `Ready` condition with
  dependents `ProvisioningSucceeded`, `ComponentsReady`,
  `ModulesReady`; InferenceService is covered by the built-in check.
  [13][14][15][16][17][18]

## 1. Which Argo CD OpenShift GitOps ships for OCP 4.22

- The gitops-operator repository has release branches up to `v1.22`;
  there is no `v1.23` branch. (`gh api
  repos/redhat-developer/gitops-operator/branches`) [1]
- Red Hat Developers, "What's new in OpenShift GitOps 1.22"
  (2026-10-06): "This version upgrades Argo CD to 3.5 from 3.4."
  [2]
- The `v1.22` branch `go.mod` requires
  `github.com/argoproj/argo-cd/v3 v3.5.7` and argocd-operator
  pseudo-version `v0.20.0-rc1.0.20261028070022-fbe713f7edcd`. Commit
  `ab157a5ecf` (2026-11-12) on that branch reads "bump ... argo-cd
  v3.5.6 -> v3.5.7". [3]
- The argocd-operator commit it pins sets
  `ArgoCDDefaultArgoVersion` to a digest commented `v3.5.6`. That is
  the community default image; the Red Hat product image is injected
  by the downstream build, so this repository's live image tag is
  unverified. [11]
- OCP support range: search-result snippets of the German and Chinese
  1.22 release notes say 1.22.0 is available on OCP 4.18 to 4.22. The
  English page returned 403, so this is unverified against the
  primary page. [19]
- Upstream argo-cd 3.5 patch releases run from v3.5.0 (2026-08-04) to
  v3.5.9 (2026-11-24). (`gh api repos/argoproj/argo-cd/releases`) [4]
- Inference: findings below are checked at argo-cd `v3.5.7`. The
  three relevant paths have the same content on `master`
  (InferenceService `health.lua` last changed 2025-11-17, commit
  `ed6fe769e6`), so any 3.5.z patch behaves the same. [5][6]

## 2. Built-in checks at argo-cd v3.5.7

`resource_customizations/` holds 112 group directories at `v3.5.7`.
[4]

| Kind                                   | Built-in `health.lua` |
| -------------------------------------- | --------------------- |
| `nvidia.com/ClusterPolicy`             | None                  |
| `datasciencecluster.opendatahub.io/*`  | None                  |
| `serving.kserve.io/InferenceService`   | Yes                   |
| `serving.kserve.io` (any other kind)   | None                  |
| `operators.coreos.com/Subscription`    | Yes                   |

- The only `serving.kserve.io` subdirectory is `InferenceService`, so
  `LLMInferenceService` and `ServingRuntime` have no built-in check.
  [4]
- Built-in wildcard directories at `v3.5.7` are
  `_.cnrm.cloud.google.com`, `_.crossplane.io` and `_.upbound.io`;
  none matches `nvidia.com` or `datasciencecluster.opendatahub.io`.
  [4][6]

### Lookup order

`GetHealthScript` in `util/lua/lua.go` resolves a script in this
order: [6]

1. An exact `group/Kind` entry in the configured resource overrides
   (from `argocd-cm`).
2. A wildcard entry in the overrides.
3. The built-in `resource_customizations/<group>/<Kind>/health.lua`.
4. A built-in wildcard directory.
5. Otherwise an empty script: "It's okay if no built-in health
   script exists."

So a `resourceHealthChecks` entry for `serving.kserve.io`
`InferenceService` would replace the built-in one, not add to it.
[6]

### No check means no effect

- `GetResourceHealth` (gitops-engine, vendored in argo-cd 3.5 under
  `gitops-engine/`) returns early with Progressing "Pending deletion"
  for objects being deleted, then tries the override, then the Go
  built-ins; for an unknown CRD it yields no health. [7]
- `controller/health.go` skips such resources:
  `if healthStatus == nil { continue }`. [8]
- Inference: today `ClusterPolicy` and `DataScienceCluster` never
  turn an Application Progressing or Degraded, and never hold back a
  sync wave.

### Sync-wave consequence of adding a check

- Argo CD applies a wave only when the previous one is in sync and
  healthy, and "it may be that the app can never get to healthy" if
  resources in the first wave stay unhealthy. [20]
- Inference: a check that returns Progressing blocks later waves in
  the same Application until it turns Healthy. A check that maps the
  GPU-less idle state to Progressing would block indefinitely.
- Since Argo CD 1.8 there is no built-in health for
  `argoproj.io/Application`; app-of-apps setups that rely on waves
  must restore it through `argocd-cm`. [21] The repository's
  `ArgoCD` CR (`okd/openshift-gitops/argocd-openshift-gitops.yaml`)
  sets no health customizations, so child Application health does not
  propagate to the parent (inference from [12] and [21]).

### The built-in InferenceService check

Behaviour of `serving.kserve.io/InferenceService/health.lua` at
`v3.5.7`: [5]

- No `status`: Progressing, "Waiting for InferenceService to report
  status...".
- Condition `Stopped` with status `True`: Suspended, "InferenceService
  is Stopped".
- `status.modelStatus.transitionStatus` other than `UpToDate`:
  `InProgress` sets progressing; any other value sets degraded.
- Every condition except `Stopped` with status `False` or `Unknown`
  counts as unhealthy and is appended to the message.
- All conditions `True` and transition `UpToDate`: Healthy.
- Otherwise the branch `elseif degraded == false and status_unknown
  >= 0` is always true when not degraded, so a `False` condition alone
  gives Progressing, never Degraded. Degraded comes only from
  `transitionStatus` (for example `BlockedByFailedLoad`,
  `InvalidSpec`). [5]
- Test fixtures cover Serverless, OpenShift, ModelMesh and
  `RawDeployment` (`healthy_raw.yaml`) objects. [5]
- Inference, unverified on a live object: `ModelStatus.TransitionStatus`
  is serialised without `omitempty` and the CRD enum allows `""` [17],
  so an object whose controller has not yet set it would read as
  degraded by this script.
- Inference, unverified: with no GPU node, a GPU-requesting predictor
  pod stays Pending, `PredictorReady` is not `True`, and the built-in
  check reports Progressing for as long as the card is absent.

## 3. ClusterPolicy status (gpu-operator v26.7.3)

Fields, from `api/nvidia/v1/clusterpolicy_types.go`: [13]

- `status.state`: enum `ignored`, `ready`, `notReady` (a `disabled`
  constant exists in Go but is not in the CRD enum).
- `status.namespace`: operator namespace.
- `status.conditions`: `[]metav1.Condition`.
- No `status.observedGeneration` field.

Condition writers, from `internal/conditions/clusterpolicy.go` and
`conditions.go` (cells give condition status, then reason): [14]

| Call                 | `Ready`              | `Error`              |
| -------------------- | -------------------- | -------------------- |
| `SetConditionsReady` | `True`, given reason | `False`, `Ready`     |
| `SetConditionsError` | `False`, `Error`     | `True`, given reason |

Reconcile outcomes, from `controllers/clusterpolicy_controller.go`:
[15][16]

| Situation                          | `state`    | Reason             |
| ---------------------------------- | ---------- | ------------------ |
| Not the oldest ClusterPolicy       | `ignored`  | (unchanged)        |
| Conflicting `GPUCluster` exists    | `notReady` | `ReconcileFailed`  |
| Controller init fails              | `notReady` | `ReconcileFailed`  |
| A state fails to reconcile         | `notReady` | `ReconcileFailed`  |
| Operands not ready (requeue 5 s)   | `notReady` | `OperandNotReady`  |
| No NFD labels (requeue 45 s)       | `ready`    | `NFDLabelsMissing` |
| NFD labels, no GPU node            | `ready`    | `NoGPUNodes`       |
| All reconciled, GPU present        | `ready`    | `Reconciled`       |

- `NoGPUNodes` message: "No GPU node found, watching for new nodes to
  join the cluster." [15]
- Other reasons defined: `NodeStatusExporterNotReady`,
  `DriverNotReady`, `PrerequisiteNotMet`. [16]
- The ignored branch sets only the state; it does not touch
  conditions. [15]
- Consistent with the prior GPU research on
  `research/nvidia-gpu-stack-ocp`, which found the idle state is
  `ready` with reason `NoGPUNodes`.

## 4. DataScienceCluster v2 status (rhods-operator rhoai-3.5.4)

Fields, from `api/datasciencecluster/v2/datasciencecluster_types.go`
and `api/common/types.go`: [17a]

- Inline `common.Status`: `phase`, `observedGeneration`,
  `conditions`.
- `relatedObjects`, `errorMessage`, `components` (per-component
  status), `release`.
- Condition fields: `type`, `status` (`True`/`False`/`Unknown`),
  `observedGeneration`, `lastTransitionTime`, `reason`, `message`,
  `severity` (defaults to Error when empty).
- `v2` is the storage version; printer columns show the `Ready`
  condition's status and reason.

How phase and `Ready` are computed: [17b]

- The DSC reconciler is built with happy condition `Ready` and
  dependents `ProvisioningSucceeded` (builder default),
  `ComponentsReady` and `ModulesReady`.
- `Ready` copies status, reason and message from the newest dependent
  that is `False` or `Unknown` and has severity Error; otherwise it is
  `True`.
- `status.phase` is set to `Not Ready`, then to `Ready` when `Ready`
  is happy; `status.observedGeneration` is updated only in that case.
  `Progressing` and `Error` phase constants exist but this path does
  not set them.
- `ProvisioningSucceeded` is `False` with reason
  `PreConditionFailed` when preconditions fail, `False` with the
  error when an action fails, and `True` otherwise. A requeue request
  from an action does not count as a failure.
- `ComponentsReady`: `False`, reason `NotReady`, message "Some
  components are not ready: ..." when an enabled component is not
  ready; `False`, reason `ProvisioningFailed` when provisioning fails;
  `True` with severity Info and reason `NoManagedComponents` when all
  components are `Removed`; `True` otherwise.
- `ModulesReady`: `False`, reason `AdminAckRequired`, "Waiting for
  upgrade gates to be acknowledged", while an upgrade gate is
  unacknowledged.
- Per-component conditions use the `Ready` suffix (`ReadySuffix`
  constant); the exact per-component type names were not checked.

## 5. Declaring checks through the ArgoCD CR

- `v1beta1` `ArgoCDSpec.ResourceHealthChecks []ResourceHealthCheck`,
  with fields `group`, `kind`, `check`. No `useOpenLibs` field. [9]
- `v1alpha1` still has `ResourceCustomizations string`, marked
  "Deprecated field. Support dropped in v1beta1 version." [10]
- argocd-operator docs: "`.spec.resourceCustomizations` field is no
  longer in support from Argo CD Operator v0.8.0 onward." [22]
- `getResourceHealthChecks` writes each entry to `argocd-cm` key
  `resource.customizations.health.` + `group_` + `kind`; an empty
  group gives `resource.customizations.health.<kind>`. [11]
- `spec.extraConfig` is copied into `argocd-cm` after these keys and
  "takes precedence over Argo CD CRD". [10][11]
- Argo CD docs: wildcards work only in the single
  `resource.customizations` key, not in the split
  `resource.customizations.health.<group>_<kind>` keys. Standard Lua
  libraries are off unless
  `resource.customizations.useOpenLibs.<group>_<kind>` is set. [23]
  Inference: both are reachable only through `extraConfig`.
- Valid return statuses: Healthy, Progressing, Degraded, Suspended.
  [23]
- OpenShift GitOps defaults: `NewCR` in
  `controllers/argocd/argocd.go` (branch `v1.22`) sets ApplicationSet,
  Controller, SSO, Grafana, HA, Redis, Repo, Server, RBAC and
  `ResourceExclusions`, and no `ResourceHealthChecks`. A code search
  of the repository (default branch) finds `resourceHealthChecks`
  only in vendored argocd-operator code, docs, examples and tests.
  [12]

Shape of an entry (format from [22], keys from [11]):

```yaml
apiVersion: argoproj.io/v1beta1
kind: ArgoCD
spec:
  resourceHealthChecks:
    - group: nvidia.com
      kind: ClusterPolicy
      check: |
        -- Lua; becomes argocd-cm key
        -- resource.customizations.health.nvidia.com_ClusterPolicy
```

## 6. Draft Lua sketches (input, not a decision)

None of these has been run against `go test ./util/lua/` or a live
object. Each states what it does when input is missing.

### ClusterPolicy

Missing `status` or `status.state`: Progressing. Missing conditions:
message stays empty. `ignored` maps to Degraded because it means a
duplicate CR. Idle (`NoGPUNodes`) maps to Healthy, so it does not
block waves.

```lua
local hs = { status = "Progressing",
             message = "Waiting for ClusterPolicy status" }
if obj.status == nil or obj.status.state == nil then
  return hs
end
local errReason, msg = nil, ""
if obj.status.conditions ~= nil then
  for _, c in ipairs(obj.status.conditions) do
    if c.type == "Ready" and c.status == "True" then
      msg = (c.reason or "") .. ": " .. (c.message or "")
    elseif c.type == "Error" and c.status == "True" then
      errReason = c.reason
      msg = (c.reason or "") .. ": " .. (c.message or "")
    end
  end
end
local s = obj.status.state
if s == "ready" then
  hs.status = "Healthy"
elseif s == "ignored" then
  hs.status = "Degraded"
  msg = "Duplicate ClusterPolicy is ignored"
elseif errReason == "ReconcileFailed" then
  hs.status = "Degraded"
else
  hs.status = "Progressing"
end
hs.message = msg
return hs
```

Open point for the decision: `ReconcileFailed` can be transient, and
`OperandNotReady` can last forever (for example a failed driver
build), so this split is a guess.

### DataScienceCluster

Missing `status` or conditions: Progressing. `ModulesReady` with
`AdminAckRequired` maps to Suspended (waits on an external action).
`ProvisioningFailed` maps to Degraded. A stale `Ready` (status
`observedGeneration` behind `metadata.generation`) maps to
Progressing.

```lua
local hs = { status = "Progressing",
             message = "Waiting for DataScienceCluster status" }
if obj.status == nil or obj.status.conditions == nil then
  return hs
end
local ready = nil
for _, c in ipairs(obj.status.conditions) do
  if c.type == "ModulesReady" and c.reason == "AdminAckRequired" then
    hs.status = "Suspended"
    hs.message = c.message or ""
    return hs
  end
  if c.type == "Ready" then ready = c end
end
if ready == nil then return hs end
hs.message = (ready.reason or "") .. ": " .. (ready.message or "")
if ready.status == "True" then
  local og = obj.status.observedGeneration or 0
  if og < (obj.metadata.generation or 0) then
    hs.status = "Progressing"
  else
    hs.status = "Healthy"
  end
elseif ready.reason == "ProvisioningFailed" then
  hs.status = "Degraded"
end
return hs
```

### InferenceService

No custom check is needed for coverage; the built-in one applies. [5]
If the repository wants Degraded on a `False` `Ready` condition, it
would have to override the whole script (section 2, lookup order).

## Not covered

- Live `argocd-cm` and installed GitOps CSV on the target cluster
  (cluster queries were not available in this session).
- `DSCInitialization`, `NodeFeatureDiscovery`, `LLMInferenceService`
  and `ServingRuntime` status fields.
- Exact per-component DSC condition type names.

## Sources

1. redhat-developer/gitops-operator branches:
   <https://github.com/redhat-developer/gitops-operator/branches>
2. Red Hat Developers, "What's new in OpenShift GitOps 1.22",
   2026-10-06:
   <https://developers.redhat.com/blog/2026/10/06/whats-new-openshift-gitops-122>
3. redhat-developer/gitops-operator `v1.22`, `go.mod` and commit
   `ab157a5ecf`:
   <https://github.com/redhat-developer/gitops-operator/blob/v1.22/go.mod>
4. argoproj/argo-cd `v3.5.7`, `resource_customizations/`; releases:
   <https://github.com/argoproj/argo-cd/tree/v3.5.7/resource_customizations>,
   <https://github.com/argoproj/argo-cd/releases>
5. argoproj/argo-cd `v3.5.7`,
   `resource_customizations/serving.kserve.io/InferenceService/`
   (`health.lua`, `health_test.yaml`, `testdata/`), and file history:
   <https://github.com/argoproj/argo-cd/tree/v3.5.7/resource_customizations/serving.kserve.io/InferenceService>
6. argoproj/argo-cd `v3.5.7`, `util/lua/lua.go` (`GetHealthScript`):
   <https://github.com/argoproj/argo-cd/blob/v3.5.7/util/lua/lua.go>
7. argoproj/argo-cd `v3.5.7`, `gitops-engine/pkg/health/health.go`
   (`GetResourceHealth`):
   <https://github.com/argoproj/argo-cd/blob/v3.5.7/gitops-engine/pkg/health/health.go>
8. argoproj/argo-cd `v3.5.7`, `controller/health.go`:
   <https://github.com/argoproj/argo-cd/blob/v3.5.7/controller/health.go>
9. argoproj-labs/argocd-operator `fbe713f7edcd`,
   `api/v1beta1/argocd_types.go`:
   <https://github.com/argoproj-labs/argocd-operator/blob/fbe713f7edcd/api/v1beta1/argocd_types.go>
10. argoproj-labs/argocd-operator `fbe713f7edcd`,
    `api/v1alpha1/argocd_types.go` (deprecation, `ExtraConfig`):
    <https://github.com/argoproj-labs/argocd-operator/blob/fbe713f7edcd/api/v1alpha1/argocd_types.go>
11. argoproj-labs/argocd-operator `fbe713f7edcd`,
    `controllers/argocd/configmap.go` and `common/defaults.go`:
    <https://github.com/argoproj-labs/argocd-operator/blob/fbe713f7edcd/controllers/argocd/configmap.go>,
    <https://github.com/argoproj-labs/argocd-operator/blob/fbe713f7edcd/common/defaults.go>
12. redhat-developer/gitops-operator `v1.22`,
    `controllers/argocd/argocd.go` (`NewCR`), plus GitHub code search
    for `resourceHealthChecks`:
    <https://github.com/redhat-developer/gitops-operator/blob/v1.22/controllers/argocd/argocd.go>
13. NVIDIA/gpu-operator `v26.7.3`,
    `api/nvidia/v1/clusterpolicy_types.go`:
    <https://github.com/NVIDIA/gpu-operator/blob/v26.7.3/api/nvidia/v1/clusterpolicy_types.go>
14. NVIDIA/gpu-operator `v26.7.3`,
    `internal/conditions/clusterpolicy.go`,
    `internal/conditions/conditions.go`:
    <https://github.com/NVIDIA/gpu-operator/tree/v26.7.3/internal/conditions>
15. NVIDIA/gpu-operator `v26.7.3`,
    `controllers/clusterpolicy_controller.go`:
    <https://github.com/NVIDIA/gpu-operator/blob/v26.7.3/controllers/clusterpolicy_controller.go>
16. NVIDIA/gpu-operator `v26.7.3`, `internal/conditions/consts.go`:
    <https://github.com/NVIDIA/gpu-operator/blob/v26.7.3/internal/conditions/consts.go>
17. red-hat-data-services/kserve `rhoai-3.5`,
    `pkg/apis/serving/v1beta1/inference_service_status.go`:
    <https://github.com/red-hat-data-services/kserve/blob/rhoai-3.5/pkg/apis/serving/v1beta1/inference_service_status.go>
    (17a) red-hat-data-services/rhods-operator `rhoai-3.5.4`,
    `api/datasciencecluster/v2/datasciencecluster_types.go`,
    `api/common/types.go`:
    <https://github.com/red-hat-data-services/rhods-operator/tree/rhoai-3.5.4/api>
    (17b) red-hat-data-services/rhods-operator `rhoai-3.5.4`,
    `internal/controller/datasciencecluster/` (controller, actions,
    support), `pkg/controller/reconciler/reconciler.go`,
    `pkg/controller/reconciler/reconciler_support.go`,
    `pkg/controller/conditions/conditions.go`,
    `internal/controller/status/status.go`:
    <https://github.com/red-hat-data-services/rhods-operator/tree/rhoai-3.5.4/internal/controller/datasciencecluster>,
    <https://github.com/red-hat-data-services/rhods-operator/tree/rhoai-3.5.4/pkg/controller>
18. Same as 5 (InferenceService built-in check).
19. Search-result snippets of Red Hat OpenShift GitOps 1.22 release
    notes (de, zh-cn); page itself returned 403:
    <https://docs.redhat.com/en/documentation/red_hat_openshift_gitops/1.22/html/release_notes/gitops-release-notes>
20. argoproj/argo-cd `v3.5.7`, `docs/user-guide/sync-waves.md`:
    <https://github.com/argoproj/argo-cd/blob/v3.5.7/docs/user-guide/sync-waves.md>
21. argoproj/argo-cd `v3.5.7`, `docs/operator-manual/health.md`,
    section "Argocd App":
    <https://github.com/argoproj/argo-cd/blob/v3.5.7/docs/operator-manual/health.md>
22. argoproj-labs/argocd-operator `fbe713f7edcd`,
    `docs/reference/argocd.md`, "Resource Customizations":
    <https://github.com/argoproj-labs/argocd-operator/blob/fbe713f7edcd/docs/reference/argocd.md>
23. Same as 21, sections "Custom Health Checks" and "Way 1".
