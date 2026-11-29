# NVIDIA GPU stack on OCP 4.22 without a card

Research for issue #116 (child of map #114). Question: how are the
Node Feature Discovery (NFD) operator and the NVIDIA GPU Operator
installed via OLM on OCP 4.22, how does a `ClusterPolicy` behave when
no GPU node exists, how is the driver built on RHCOS, what does the
idle stack cost, what is specific to a GeForce RTX 4090 eGPU, and how
does vLLM in OpenShift AI consume the GPU?

Researched 2026-11-29 against OCP 4.22.17. Every claim carries a
source in brackets; the numbered list is at the end. "Inference"
marks a conclusion drawn from sources rather than stated by them.

docs.redhat.com returned HTTP 403 to the fetch tool, so Red Hat
content comes from the OKD 4.22 docs (same upstream text), from Red
Hat source repos, or from search-result snippets, as noted per claim.

## Summary

- NFD: package `nfd`, catalog `redhat-operators`, channel `stable`,
  namespace `openshift-nfd`, OperatorGroup targeting that namespace,
  plus a `NodeFeatureDiscovery` CR. [1][3]
- GPU Operator: package `gpu-operator-certified`, catalog
  `certified-operators`, channel `v26.7` (default on this cluster),
  namespace `nvidia-gpu-operator`, OperatorGroup targeting that
  namespace, plus a `ClusterPolicy` named `gpu-cluster-policy`.
  [1][2][4]
- With no GPU node the operator creates no operand DaemonSets and sets
  `ClusterPolicy.status.state: ready` with condition reason
  `NoGPUNodes`. It does not degrade. [6][17]
- Argo CD has no built-in health check for `ClusterPolicy` or
  `NodeFeatureDiscovery`, so those resources do not affect app health
  unless a custom check is added. `Subscription` has a built-in
  check. [10][11][12]
- Driver: built in-cluster with the Driver Toolkit (DTK) by default
  on OpenShift; entitlement-free. Precompiled RHCOS driver images
  from Red Hat are an alternative. [6][13][14][15]
- Idle cost: roughly 0.31 CPU and 456 MiB of requests in total, from
  the operator and NFD pods only. [9][17][19]
- RTX 4090: the driver branch supports it, but NVIDIA states the GPU
  Operator supports data-center GPUs only; GeForce is unsupported,
  not blocked. [18][20][21]
- vLLM: the `vllm-cuda-runtime` ServingRuntime recommends
  `nvidia.com/gpu`; the GPU is requested through the
  InferenceService resources or a HardwareProfile. Time-slicing adds
  no isolation and MIG is not available on a 4090. [26][27][29][30]

## Live cluster snapshot

Read-only queries against the target cluster on 2026-11-29.

| Item                         | Value                                     |
| ---------------------------- | ----------------------------------------- |
| Cluster version              | 4.22.17                                   |
| RHCOS                        | 9.8.20260929-0, kernel 5.14.0-687.53.1    |
| `nfd` catalog / channel      | `redhat-operators` / `stable`             |
| `nfd` current CSV            | `nfd.4.22.0-202611040403`                 |
| `gpu-operator-certified`     | `certified-operators`, default `v26.7`    |
| GPU Operator current CSV     | `gpu-operator-certified.v26.7.3`          |
| Other GPU Operator channels  | `stable` (=v26.7.3), `v26.3`, `v25.10`... |
| DTK imagestream tags         | `9.8.20260929-0`, `latest`                |
| `rhods-operator` default     | `stable-3.x` (3.5.4)                      |
| NFD / GPU Operator installed | No (no `ClusterPolicy` CRD present)       |

Commands:

```shell
kubectl get packagemanifest -n openshift-marketplace \
  gpu-operator-certified nfd -o yaml
kubectl get imagestream driver-toolkit -n openshift
kubectl get clusterversion version
kubectl get nodes -o wide
kubectl get clusterpolicy -A   # error: resource type not found
```

Other observations at query time:

- The CSV for `opendatahub-operator.v1.5.0` is installed on this OCP
  cluster. Mid-task, the maintainer stated the target: Open Data Hub
  enabled only for OKD, OpenShift AI (`rhods-operator`) enabled only
  for OCP, both disabled by default. This document assumes
  OpenShift AI on OCP.
- Both MachineConfigPools reported `UPDATING=True`, with one master
  and one worker `SchedulingDisabled`: a MachineConfig rollout was in
  progress. Not related to this question, but worth knowing before
  reading node state. (`kubectl get mcp`, `kubectl get nodes`)
- Both workers already have the capacity named in #114: worker1
  4 CPU / ~31 GiB, worker2 12 CPU / ~62 GiB (`kubectl get node -o
  jsonpath='{.status.capacity}'`).

## 1. NFD operator via OLM

Install manifests, as documented for 4.22 [3] and matching the
package manifest [1]:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: openshift-nfd
  labels:
    openshift.io/cluster-monitoring: "true"
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: openshift-nfd
  namespace: openshift-nfd
spec:
  targetNamespaces:
    - openshift-nfd
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: nfd
  namespace: openshift-nfd
spec:
  channel: stable
  installPlanApproval: Automatic
  name: nfd
  source: redhat-operators
  sourceNamespace: openshift-marketplace
```

- The CSV supports `OwnNamespace` and `SingleNamespace` only, not
  `AllNamespaces`, so the OperatorGroup must name a target namespace.
  Suggested namespace is `openshift-nfd`; the CSV sets
  `operatorframework.io/cluster-monitoring: "true"`. [1]
- Only one channel, `stable`, exists; it tracks the OCP minor
  (`nfd.4.22.0-...`, `olm.skipRange: >=4.9.0 <4.22.0-...`). [1]
- The operand is deployed by a `NodeFeatureDiscovery` CR
  (`nfd.openshift.io/v1`), typically `nfd-instance` in
  `openshift-nfd`. [3]
- The 4.22 docs say `spec.operand.image` is mandatory since 4.12 when
  the CR is created by CLI. [3] The release-4.22 operator source falls
  back to the `NODE_FEATURE_DISCOVERY_IMAGE` env var from its CSV
  when the field is empty. [9] Inference: leaving it empty in Git lets
  the operand image follow operator upgrades; pinning it in Git would
  freeze it.
- The CSV `alm-examples` CR sets `workerConfig.configData` with
  `sources.pci.deviceClassWhitelist: ["0200", "03", "12"]` and
  `deviceLabelFields: [vendor]`. [1] The docs give the default
  whitelist as `["03", "0b40", "12"]`. [3] Class `03` (display
  controllers) covers a GeForce card, which yields the label
  `feature.node.kubernetes.io/pci-10de.present=true` (10de is
  NVIDIA's PCI vendor ID). [5]
- Operands: `nfd-controller-manager` (operator), `nfd-master`
  (Deployment, 1 replica), `nfd-gc` (Deployment, 1 replica),
  `nfd-worker` (DaemonSet). The topology updater is off by default.
  [3][9]
- `nfd-worker` node affinity: nodes without the `master` role, or
  nodes with the `worker` role. On this cluster that is the two
  workers. [9]

## 2. NVIDIA GPU Operator via OLM

Install manifests per NVIDIA's OpenShift guide [4], with values from
the live package manifest [1]:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: nvidia-gpu-operator
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: nvidia-gpu-operator-group
  namespace: nvidia-gpu-operator
spec:
  targetNamespaces:
    - nvidia-gpu-operator
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: gpu-operator-certified
  namespace: nvidia-gpu-operator
spec:
  channel: v26.7
  installPlanApproval: Manual          # NVIDIA's example
  name: gpu-operator-certified
  source: certified-operators
  sourceNamespace: openshift-marketplace
  startingCSV: gpu-operator-certified.v26.7.3
```

- The CSV supports `OwnNamespace` and `SingleNamespace` only. Its
  suggested namespace is `nvidia-gpu-operator`. [1]
- NVIDIA says installing elsewhere means the operator does not enable
  Prometheus monitoring for the namespace. [4] The source confirms
  this: the operator adds `openshift.io/cluster-monitoring=true` only
  when the namespace is `nvidia-gpu-operator`, and never overrides a
  value that is already set. [7]
- Channels are per release (`v26.7`, `v26.3`, ...) plus `stable`.
  NVIDIA's page shows `v26.3` as the default and `v26.7` as an
  alternative [4], but on this cluster the default channel is already
  `v26.7` (CSV v26.7.3, released 2026-11-17). [1][16] The doc
  example lags the catalog.
- NVIDIA's example uses `installPlanApproval: Manual` with
  `startingCSV` and an `oc patch` to approve the InstallPlan. [4]
  This repository's operator charts use `Automatic` (for example
  `okd/openshift-vertical-pod-autoscaler-operator`).
- NFD is step 1 of NVIDIA's install steps. [5][13] GPU nodes are
  discovered from the NFD labels `pci-10de.present`,
  `pci-0302_10de.present` or `pci-0300_10de.present`, after which the
  operator writes `nvidia.com/gpu.present=true`. [7]
- Owned CRDs in v26.7.3: `clusterpolicies.nvidia.com`,
  `nvidiadrivers.nvidia.com`, `gpuclusters.nvidia.com`, and two
  `resource.nvidia.com` DRA CRDs. [1]

### ClusterPolicy

NVIDIA says to create the `ClusterPolicy` from the CSV's
`alm-examples`, and warns that an empty spec fails to deploy. [4] The
v26.7.3 example (abridged from the live package manifest) [1]:

```yaml
apiVersion: nvidia.com/v1
kind: ClusterPolicy
metadata:
  name: gpu-cluster-policy
spec:
  operator:
    use_ocp_driver_toolkit: true
  cdi:
    enabled: true
  driver:
    enabled: true
    useNvidiaDriverCRD: false
    kernelModuleType: auto
    upgradePolicy:
      autoUpgrade: true
      maxParallelUpgrades: 1
  devicePlugin:
    enabled: true
    config: {name: "", default: ""}
  dcgm: {enabled: true}
  dcgmExporter:
    enabled: true
    serviceMonitor: {enabled: true}
  gfd: {enabled: true}
  migManager: {enabled: true}
  nodeStatusExporter: {enabled: true}
  toolkit: {enabled: true}
  mig: {strategy: single}
  daemonsets:
    updateStrategy: RollingUpdate
  gds: {enabled: false}
  vgpuManager: {enabled: false}
  sandboxWorkloads: {enabled: false}
```

- `ClusterPolicy` is cluster-scoped; status has `state`
  (`ignored`, `ready`, `notReady`), `namespace` and standard
  `conditions`. [8]
- `spec.psa.enabled` (Pod Security Admission labels on the operator
  namespace) defaults to false. [8]
- Success is `State: ready`; NVIDIA advises 10 to 20 minutes before
  troubleshooting a real GPU install. [4]

## 3. ClusterPolicy with no GPU node

From the v26.7.3 controller source:

- Each reconcile lists nodes, counts those with
  `nvidia.com/gpu.present=true`, and records whether any NFD label
  exists. [7]
- For every DaemonSet-based state, when there are no GPU nodes the
  controller logs "No GPU node in the cluster, do not create
  DaemonSets" and returns `Ready`. No driver, toolkit, device plugin,
  DCGM or validator pods are created. [17]
- A DaemonSet with `desiredNumberScheduled == 0` also counts as
  `Ready`. [17]
- If all states are ready and there are no GPU nodes, the CR gets
  `status.state: ready` and a Ready condition with reason
  `NoGPUNodes` and message "No GPU node found, watching for new nodes
  to join the cluster." [6][10]
- If no node carries any NFD label at all (for example NFD not yet
  installed), the CR is still set `ready`, with reason
  `NFDLabelsMissing`, and the controller requeues every 45 seconds.
  [6]
- When a GPU node appears later, the node watch triggers a reconcile
  and the operands are created then. [6][17]

So an idle `ClusterPolicy` reports healthy. It does not degrade and
does not loop on errors. One precondition: `getGPUNodeOSInfo` and DTK
image lookup only run when GPU nodes exist, so a missing DTK image
cannot fail the idle state. [7]

## 4. Argo CD health implications

- Argo CD ships Lua health checks per group/kind under
  `resource_customizations/`. `operators.coreos.com/Subscription` has
  one; `nvidia.com` and `nfd.openshift.io` have none. [11]
- With no health check, `GetResourceHealth` returns nil [12] and the
  app health aggregation skips resources whose health is nil
  (`if healthStatus == nil { continue }`). [12] So `ClusterPolicy`
  and `NodeFeatureDiscovery` never turn an Application Degraded or
  Progressing by themselves.
- Argo CD docs: CRDs lack a standard status format, so Argo CD can
  only judge their health with a custom check, configured as
  `resource.customizations.health.<group>_<kind>`. [10a]
- The built-in `Subscription` check reports Progressing while an
  InstallPlan is pending. On the current master, a pending Manual
  upgrade approval with an already installed CSV is treated as
  healthy. [11] Whether the Argo CD version shipped with OpenShift
  GitOps 1.22 includes that branch was not checked.
- Inference: a custom check keyed on `status.state` (`ready` to
  Healthy, `notReady` to Progressing) would stay Healthy while the
  card is absent, because the idle state is `ready` (section 3).
- The `ClusterPolicy` CRD exists only after the CSV installs. This
  repository already guards such CRs with
  `.Capabilities.APIVersions.Has` (see
  `okd/openshift-vertical-pod-autoscaler-operator/templates/`
  `VerticalPodAutoscalerController-default.yaml`).

## 5. Driver build on RHCOS

- Driver Toolkit: a container image in every OCP release, with kernel
  packages that match the node OS kernel. It is used for building
  out-of-tree driver containers and "removes the entitlement step".
  [14]
- NVIDIA: from OCP 4.9.9 the GPU Operator installs without
  entitlement; "Entitled NVIDIA driver builds are deprecated and not
  supported"; on newer OCP the driver build relies on DTK. [13]
- In the source, DTK is requested by default on OpenShift unless
  `operator.use_ocp_driver_toolkit` is false. It is enabled only when
  the `driver-toolkit` imagestream exists and GPU nodes carry the NFD
  `OSTREE_VERSION` label. [7] On this cluster the imagestream
  `openshift/driver-toolkit` has the tag `9.8.20260929-0`, which
  matches the RHCOS version. (`kubectl get imagestream driver-toolkit
  -n openshift`)
- With DTK the driver DaemonSet name includes the RHCOS version, and
  the `openshift-driver-toolkit-ctr` container logs show the build. [4]
  The operator keeps one driver DaemonSet per RHCOS version in use.
  [17] Inference: each OCP upgrade that changes RHCOS triggers a new
  in-cluster driver build on the GPU node.
- The default driver in v26.7 is `595.91.07` (`nvcr.io/nvidia/driver`).
  [4][18]
- Precompiled alternative: Red Hat publishes precompiled images as
  `registry.redhat.io/nvidia/gpu-driver-rhel9`, with fixed and
  floating tags. You set `driver.usePrecompiled: true`, `repository`,
  `image` and `version`, plus an `imagePullSecrets` secret for
  `registry.redhat.io` in `nvidia-gpu-operator`. An image must exist
  for the target kernel before a cluster upgrade, or the driver pods
  cannot initialize. No vGPU or GDS support. [15] When precompiled is
  used, the operator disables DTK. [7] NVIDIA's platform matrix lists
  precompiled drivers only for Ubuntu. [18] The Red Hat-built images
  are documented on NVIDIA's OpenShift pages only. [15]

## 6. Idle resource cost

Requests and limits from source manifests (not measured):

| Pod                      | Count     | CPU req | Mem req | CPU lim | Mem lim |
| ------------------------ | --------- | ------- | ------- | ------- | ------- |
| `gpu-operator`           | 1         | 200m    | 200Mi   | 500m    | 1Gi     |
| `nfd-controller-manager` | 1         | none    | none    | none    | none    |
| `nfd-master`             | 1         | 100m    | 128Mi   | 300m    | 4Gi     |
| `nfd-gc`                 | 1         | none    | none    | none    | none    |
| `nfd-worker`             | 1/worker  | 5m      | 64Mi    | 200m    | 512Mi   |
| GPU operands             | 0 (idle)  | -       | -       | -       | -       |

Sources: GPU Operator CSV deployment, `priorityClassName:
system-node-critical`, 1 replica [19]; NFD CSV manager `resources:
{}` [9]; NFD master and worker in the operator code [9]; no GPU
operands while idle [17].

Total requests with two workers: about 310m CPU and 456Mi memory.
The certified CSV in the catalog was not inspected for its deployment
spec (package manifests omit it). The numbers above come from the
NVIDIA GitHub bundle for the same tag. Verify after install with
`kubectl top pods -n nvidia-gpu-operator` and `-n openshift-nfd`.

## 7. RTX 4090 as an eGPU on an Intel NUC

Support status:

- NVIDIA's GPU Operator platform page lists data-center, RTX PRO,
  RTX A-series and similar products. GeForce is not mentioned. [18]
- An NVIDIA contributor on the gpu-operator tracker: "gpu-operator
  supports datacenter specific gpu products. Gaming card listed in
  the ticket (RTX 4090) is not supported". [20]
- The R595 Linux driver lists "NVIDIA GeForce RTX 4090", device ID
  2684. [21]
- A community issue shows a GeForce RTX 4090 exposed as
  `nvidia.com/gpu` by the operator's device plugin; the device plugin
  does not support mixed GPU types per node. [22]
- Inference: expect it to work, but without NVIDIA or Red Hat
  support, and a GeForce-specific problem may get no fix.

Kernel modules:

- `driver.kernelModuleType`: `auto` (default), `open`, or
  `proprietary`. `auto` picks "the recommended kernel module type ...
  based on the GPU devices on the host and the driver branch". The
  older `useOpenKernelModules` field is deprecated and ignored. [8]
- Driver README: the proprietary flavour covers Turing, Ampere, Ada
  and Hopper; Blackwell and later need the open modules. Installation
  defaults to open, and NVIDIA recommends open modules "on all GPUs
  that support it". [23] The 4090 is Ada, so both flavours apply.
- Inference: `auto` on R595 will most likely choose open modules for
  the 4090. Not verified on hardware.

eGPU caveats:

- Driver README: eGPUs "commonly connected via Thunderbolt" are
  supported. Hot-unplug while in use is not guaranteed to be
  stable. [24]
- Thunderbolt security levels `user` and `secure` create no PCIe
  tunnel until the device's sysfs `authorized` attribute is set to 1.
  `none` (often "Legacy" in the BIOS) connects automatically. A udev
  rule can authorize devices, which bypasses the security level. A
  safer variant authorizes only when `iommu_dma_protection` is 1. [25]
- Not checked: whether RHCOS ships `boltd`. Inference: on RHCOS the
  choices are a BIOS security level of `none`, or a udev rule
  delivered by MachineConfig.
- Inference (no primary source fetched): OCuLink is a plain PCIe
  cable with no Thunderbolt authorization layer. Both links carry
  PCIe x4 bandwidth at most, which mainly affects model load time.
  The enclosure should be powered before the NUC boots, because MCO
  rollouts reboot the node.

## 8. vLLM in OpenShift AI and the GPU

- The `vllm-cuda-runtime-template` defines the ServingRuntime
  `vllm-cuda-runtime` ("vLLM NVIDIA GPU ServingRuntime for KServe",
  runtime version v0.21.0 upstream). It has the annotation
  `opendatahub.io/recommended-accelerators: '["nvidia.com/gpu"]'`
  and a 2Gi memory-backed `/dev/shm`. It requests no GPU itself. [26]
- The GPU is requested per InferenceService (container resource
  `nvidia.com/gpu`) or injected by a HardwareProfile. A
  HardwareProfile (`infrastructure.opendatahub.io/v1`) has
  `identifiers` (`identifier`, `minCount`, `maxCount`,
  `defaultCount`, `resourceType: Accelerator`) and `scheduling`
  (`type: Node` with `nodeSelector` and `tolerations`, or
  `type: Queue` with a Kueue local queue). It also has a `dra` field.
  [27]
- Search snippets of the RHOAI 3.4/3.5 docs: the vLLM NVIDIA runtime
  requires GPU support enabled (NFD plus GPU Operator); the docs use
  a toleration for key `nvidia.com/gpu`, effect `NoSchedule`; the
  dashboard matches a hardware profile's accelerator to compatible
  runtimes. [28] Full pages not read (HTTP 403).

Time-slicing on a single card:

- Configured with a device-plugin ConfigMap in `nvidia-gpu-operator`
  (`version: v1`, `sharing.timeSlicing.resources[].replicas`),
  referenced from `ClusterPolicy.spec.devicePlugin.config`, and
  selected per node with the label `nvidia.com/device-plugin.config`
  or a cluster default. Capacity then shows `replicas` times
  `nvidia.com/gpu`. [29]
- "Unlike MIG, there is no memory or fault-isolation between
  replicas", and compute is shared equally among processes. [29]
- MIG is not available on any GeForce or Ada GPU. [30]
- vLLM's `--gpu-memory-utilization` is a per-instance fraction. In
  current vLLM docs the default is 1.0 on CUDA with the extensible
  KV cache, otherwise 0.92. A second instance on the same GPU must
  have its fraction lowered explicitly. [31] RHOAI's v0.21.0 runtime
  may have a different default; not checked.
- Inference: for one 4090 and one vLLM model, time-slicing adds
  nothing. It only matters to co-host a second small GPU workload,
  and then each tenant's memory fraction must be set by hand.

## Open points not verified

- Exact text of the RHOAI 3.5 "Enabling NVIDIA GPUs" and hardware
  profile chapters (docs.redhat.com blocked the fetch).
- Whether RHOAI 3.5 creates a default NVIDIA HardwareProfile itself.
- Argo CD version in OpenShift GitOps 1.22 and its `Subscription`
  health logic; whether the GitOps `ArgoCD` CR field for custom
  health checks is `resourceHealthChecks`.
- Deployment resources in the certified (catalog) GPU Operator CSV.
- Whether `boltd` exists on RHCOS 9.8.
- Pod Security needs of both namespaces. Inference only: driver,
  toolkit and nfd-worker pods use host access and need `privileged`.

## Recommendation (input for later decisions, not a decision)

1. Two leaf charts under `okd/`, one Application each in
   `okd/_start/templates`: NFD (`openshift-nfd`) and GPU Operator
   (`nvidia-gpu-operator`). Both `use: false` in
   `okd/_start/values.yaml`, enabled in `values-ocp.yaml`. That
   matches the maintainer's direction: ODH for OKD, RHOAI for OCP.
2. Use the suggested namespaces. The GPU Operator's own monitoring
   logic only applies in `nvidia-gpu-operator`. Set
   `openshift.io/cluster-monitoring: "true"` in Git on both so it is
   declarative.
3. Subscriptions: `nfd`/`stable`/`redhat-operators`;
   `gpu-operator-certified`/`v26.7`/`certified-operators`. Pin a
   versioned GPU channel rather than `stable`. `Automatic` approval
   matches the repo; NVIDIA's `Manual` example needs a non-GitOps
   approval step. Choose one explicitly.
4. `NodeFeatureDiscovery` without `operand.image`. Keep PCI class
   `03` in the whitelist.
5. `ClusterPolicy` copied from the v26.7.3 `alm-examples`: DTK on,
   `kernelModuleType: auto`, no driver version override. Guard it
   with `.Capabilities.APIVersions.Has "nvidia.com/v1/ClusterPolicy"`
   like the VPA chart. Defer precompiled drivers; they add a
   registry pull secret and a per-kernel image dependency.
6. Add an Argo CD health check for `nvidia.com/ClusterPolicy` on
   `status.state`. It stays Healthy while idle and shows real
   failures once the card arrives.
7. Budget about 0.31 CPU and 0.5 GiB of requests for the idle stack.
   `nfd-worker` lands on both workers.
8. Record in the README that the 4090 is unsupported by NVIDIA for
   the GPU Operator, and the Thunderbolt authorization question for
   when the card arrives.
9. No time-slicing at first: one vLLM InferenceService owns the card
   via `nvidia.com/gpu: 1`, ideally through a HardwareProfile.

## Sources

1. Live cluster: `kubectl get packagemanifest -n
   openshift-marketplace gpu-operator-certified nfd -o yaml`
   (channels, CSV annotations, installModes, `alm-examples`).
2. NVIDIA, Installing the NVIDIA GPU Operator on OpenShift:
   <https://docs.nvidia.com/datacenter/cloud-native/openshift/latest/install-gpu-ocp.html>
3. OKD 4.22, Node Feature Discovery Operator (mirror of the Red Hat
   4.22 chapter
   <https://docs.redhat.com/en/documentation/openshift_container_platform/4.22/html/specialized_hardware_and_driver_enablement/psap-node-feature-discovery-operator>):
   <https://docs.okd.io/4.22/hardware_enablement/psap-node-feature-discovery-operator.html>
4. Same as 2 (Subscription, ClusterPolicy, verification).
5. NVIDIA, Installing the NFD Operator on OpenShift:
   <https://docs.nvidia.com/datacenter/cloud-native/openshift/latest/install-nfd.html>
6. NVIDIA/gpu-operator v26.7.3,
   `controllers/clusterpolicy_controller.go`:
   <https://github.com/NVIDIA/gpu-operator/blob/v26.7.3/controllers/clusterpolicy_controller.go>
7. NVIDIA/gpu-operator v26.7.3, `controllers/state_manager.go`:
   <https://github.com/NVIDIA/gpu-operator/blob/v26.7.3/controllers/state_manager.go>
8. NVIDIA/gpu-operator v26.7.3, `api/nvidia/v1/clusterpolicy_types.go`:
   <https://github.com/NVIDIA/gpu-operator/blob/v26.7.3/api/nvidia/v1/clusterpolicy_types.go>
9. openshift/cluster-nfd-operator release-4.22:
   `manifests/stable/manifests/nfd.clusterserviceversion.yaml`,
   `internal/deployment/deployment.go`,
   `internal/daemonset/daemonset.go`, `internal/daemonset/worker.go`,
   `internal/controllers/nodefeaturediscovery_reconciler.go`:
   <https://github.com/openshift/cluster-nfd-operator/tree/release-4.22>
10. NVIDIA/gpu-operator v26.7.3, `internal/conditions/consts.go`:
    <https://github.com/NVIDIA/gpu-operator/blob/v26.7.3/internal/conditions/consts.go>
    (10a) Argo CD, Resource Health:
    <https://argo-cd.readthedocs.io/en/stable/operator-manual/health/>
11. argoproj/argo-cd master, `resource_customizations/` and
    `operators.coreos.com/Subscription/health.lua`:
    <https://github.com/argoproj/argo-cd/tree/master/resource_customizations>
12. argoproj/gitops-engine `pkg/health/health.go`
    (`GetResourceHealth`) and argoproj/argo-cd `controller/health.go`:
    <https://github.com/argoproj/gitops-engine/blob/master/pkg/health/health.go>,
    <https://github.com/argoproj/argo-cd/blob/master/controller/health.go>
13. NVIDIA, GPU Operator on OpenShift, steps overview:
    <https://docs.nvidia.com/datacenter/cloud-native/openshift/latest/steps-overview.html>
14. OKD 4.22, Driver Toolkit (mirror of the Red Hat chapter
    `psap-driver-toolkit`):
    <https://docs.okd.io/4.22/hardware_enablement/psap-driver-toolkit.html>
15. NVIDIA, Precompiled Drivers for the GPU Operator for RHCOS:
    <https://docs.nvidia.com/datacenter/cloud-native/openshift/latest/gpu-operator-with-precompiled-drivers.html>
16. NVIDIA/gpu-operator releases (`gh api
    repos/NVIDIA/gpu-operator/releases`): v26.7.3 published
    2026-11-17. <https://github.com/NVIDIA/gpu-operator/releases>
17. NVIDIA/gpu-operator v26.7.3, `controllers/object_controls.go`
    (`DaemonSet`, `isDaemonSetReady`):
    <https://github.com/NVIDIA/gpu-operator/blob/v26.7.3/controllers/object_controls.go>
18. NVIDIA, GPU Operator platform support:
    <https://docs.nvidia.com/datacenter/cloud-native/gpu-operator/latest/platform-support.html>
19. NVIDIA/gpu-operator v26.7.3,
    `bundle/manifests/gpu-operator-certified.clusterserviceversion.yaml`:
    <https://github.com/NVIDIA/gpu-operator/blob/v26.7.3/bundle/manifests/gpu-operator-certified.clusterserviceversion.yaml>
20. NVIDIA/gpu-operator issue 607, contributor comment:
    <https://github.com/NVIDIA/gpu-operator/issues/607#issuecomment-3523959981>
21. NVIDIA Linux driver 595.58.03 README, supported chips:
    <https://download.nvidia.com/XFree86/Linux-x86_64/595.58.03/README/supportedchips.html>
22. NVIDIA/gpu-operator issue 1079:
    <https://github.com/NVIDIA/gpu-operator/issues/1079>
23. NVIDIA Linux driver 595.58.03 README, open kernel modules:
    <https://download.nvidia.com/XFree86/Linux-x86_64/595.58.03/README/kernel_open.html>
24. NVIDIA Linux driver 595.58.03 README, external GPUs:
    <https://download.nvidia.com/XFree86/Linux-x86_64/595.58.03/README/egpu.html>
25. Linux kernel, USB4 and Thunderbolt admin guide:
    <https://docs.kernel.org/admin-guide/thunderbolt.html>
26. opendatahub-io/odh-model-controller,
    `config/runtimes/vllm/vllm-cuda-template.yaml` (branch
    `incubating`):
    <https://github.com/opendatahub-io/odh-model-controller/blob/incubating/config/runtimes/vllm/vllm-cuda-template.yaml>
27. opendatahub-io/opendatahub-operator,
    `api/infrastructure/v1/hardwareprofile_types.go`:
    <https://github.com/opendatahub-io/opendatahub-operator/blob/main/api/infrastructure/v1/hardwareprofile_types.go>
28. Red Hat OpenShift AI 3.5 docs (search-result snippets only):
    <https://docs.redhat.com/en/documentation/red_hat_openshift_ai_self-managed/3.5/html/configuring_your_model-serving_platform/configuring-your-model-serving-platform_rhoai-admin>,
    <https://docs.redhat.com/en/documentation/red_hat_openshift_ai_self-managed/3.5/html/working_with_accelerators/working-with-hardware-profiles_accelerators>
29. NVIDIA, Time-slicing NVIDIA GPUs in OpenShift:
    <https://docs.nvidia.com/datacenter/cloud-native/openshift/latest/time-slicing-gpus-in-openshift.html>
30. NVIDIA MIG user guide, supported GPUs:
    <https://docs.nvidia.com/datacenter/tesla/mig-user-guide/supported-gpus.html>
31. vLLM engine arguments:
    <https://docs.vllm.ai/en/latest/configuration/engine_args.html>
