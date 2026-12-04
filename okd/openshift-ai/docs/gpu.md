# NVIDIA GPU Operator

The NVIDIA GPU Operator and its ClusterPolicy run on OCP. The operator
creates its operand DaemonSets only once a node has an NVIDIA GPU, and
their pods run only on such nodes. It finds them through NFD's PCI
labels, so it needs NFD first (see
[Node Feature Discovery](node-feature-discovery.md)). It is enabled on
OCP only (`openshiftAiNvidiaGpuOperator.use: true` in
`okd/_start/values-ocp.yaml`); OKD and hcp inherit `false`.

## Applications

| Application                                 | Wave | Chart                                       |
| ------------------------------------------- | ---- | ------------------------------------------- |
| okd-openshift-ai-nvidia-gpu-operator        | 0    | okd/openshift-ai-nvidia-gpu-operator        |
| okd-openshift-ai-nvidia-gpu-operator-config | 11   | okd/openshift-ai-nvidia-gpu-operator-config |

Both use project `openshift-ai` and namespace `nvidia-gpu-operator`.
The `-config` Application sets `CreateNamespace=false` (the operator
Application owns the namespace), has the same retry as the other
`-config` Applications (10 times, 30s doubling to 5m). It follows the
parent `use`. Wave 11 orders its creation after the NFD CR's
Application (wave 10), but Argo CD does not wait for that Application
to be healthy, so the ClusterPolicy can apply first and reports
`NFDLabelsMissing` until NFD has labelled a node. The ClusterPolicy
carries `argocd.argoproj.io/sync-options: Prune=false,Delete=false`:
Argo CD never prunes or deletes it, and turning the parent `use` off
leaves it in the cluster. Removing it is a manual
`oc delete clusterpolicy gpu-cluster-policy`.

Flags in `okd/_start/values.yaml` (`openshiftAiNvidiaGpuOperator`):

| Key              | Value               | What and why                                                                                                            |
| ---------------- | ------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| use              | false (true on OCP) | Installs the operator. Off in base so only OCP gets it.                                                                 |
| namespace        | nvidia-gpu-operator | The operator's suggested namespace (CSV annotation).                                                                    |
| podSecurityLevel | privileged          | Operand DaemonSets run privileged containers with hostPath volumes, some hostPID, which restricted and baseline forbid. |

Keep admin on the `nvidia-gpu-operator` namespace to cluster admins and
run nothing else there: it is at the privileged Pod Security level (the
SCCs still gate which pods may use it).

A GPU model is served by an instance under `cuda.instances` of
`okd/openshift-ai-inference`; see [inference.md](inference.md) under
"Instances".

## Cost and status by node

- Always runs: the operator Deployment (not privileged).
- Runs only on nodes with the NVIDIA PCI label: the driver (built
  in-cluster by the Driver Toolkit), container toolkit, device plugin,
  DCGM exporter, GPU feature discovery, MIG manager and the
  validators. The operator creates these operand DaemonSets only when
  such a node exists (source: `DaemonSet()` in
  `controllers/object_controls.go`, which skips them while
  `hasGPUNodes` is false; `hasGPUNodes` is set in
  `controllers/state_manager.go`). The ServiceMonitor for
  the DCGM exporter always exists and has a target only on those
  nodes.
- Status: with no labelled GPU node the ClusterPolicy is `ready` with
  reason `NoGPUNodes`, and Argo CD shows
  `okd-openshift-ai-nvidia-gpu-operator-config` Healthy. Before NFD
  has labelled any node it is `ready` with `NFDLabelsMissing`
  (Progressing, requeue 45s).
- A GPU model runs only as an instance under `cuda.instances`; with no
  cuda instance, no cuda ServingRuntime or InferenceService renders.

## Settings

| Setting                         | Value                             | What and why                                                                                                                                                                                                            |
| ------------------------------- | --------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Subscription name               | gpu-operator-certified            | The certified OLM package. Source certified-operators.                                                                                                                                                                  |
| channel                         | v26.7                             | Exists in the bundle (channels `stable,v26.7`; v26.7.3 is the latest 26.7 patch).                                                                                                                                       |
| installPlanApproval             | Automatic                         | Operator updates install without approval. NVIDIA's docs use Manual with a pinned `startingCSV`; no `startingCSV` is set so the channel head installs.                                                                  |
| OperatorGroup                   | targets its own namespace         | The CSV supports only OwnNamespace and SingleNamespace.                                                                                                                                                                 |
| Namespace labels                | privileged x3, label sync "false" | Every GPU Operator DaemonSet has a privileged container and hostPath volumes (several hostPID). Label sync "false" stops OpenShift rewriting the levels. Only applied when `argo.common.enableLabelManagement` is true. |
| openshift.io/cluster-monitoring | "true"                            | Matches the CSV annotation `operatorframework.io/cluster-monitoring`.                                                                                                                                                   |
| ClusterPolicy name              | gpu-cluster-policy                | The CSV alm-example and NVIDIA docs.                                                                                                                                                                                    |
| operator.use_ocp_driver_toolkit | true                              | Builds the driver in-cluster with the Driver Toolkit; no entitlement needed. Also the default on OpenShift.                                                                                                             |
| psa.enabled                     | omitted (false)                   | Default false. Git sets the namespace labels instead of the operator.                                                                                                                                                   |
| driver version and repository   | omitted                           | The operator uses its default driver image from the CSV.                                                                                                                                                                |
| GPUCluster, NVIDIADriver        | not created                       | GPUCluster and ClusterPolicy cannot co-exist; NVIDIADriver is the CRD-driven driver path, off here (`useNvidiaDriverCRD: false`).                                                                                       |
| other ClusterPolicy fields      | the CSV alm-example               | Rendered verbatim so operator defaults are not guessed. Field reference: [clusterpolicy_types.go](https://github.com/NVIDIA/gpu-operator/blob/v26.7.3/api/nvidia/v1/clusterpolicy_types.go).                            |

The ClusterPolicy renders only when the cluster serves
`nvidia.com/v1/ClusterPolicy` (API guard, as in the other `-config`
charts); locally pass `--api-versions nvidia.com/v1/ClusterPolicy`.
The AppProject lists `ClusterPolicy` (nvidia.com) in
`clusterResourceWhitelist` and the namespace in `destinations`, and the
Argo CD application controller ClusterRole lists the `nvidia.com` group.

## Health check (nvidia.com/ClusterPolicy)

The Lua check is in `spec.resourceHealthChecks` of
`okd/openshift-gitops/argocd-openshift-gitops.yaml`, ungated. The
message is `<state> (<reason>): <condition message>`, without the
reason part when the reason is empty and without the colon part when
the condition has no message. On `ready` the
reason is on the `Ready` condition; on `notReady` it is on the `Error`
condition (`Ready` then has reason `Error`). `ignored` sets no
conditions.

| Live status                                  | Health      |
| -------------------------------------------- | ----------- |
| no `status` / no `state`                     | Progressing |
| `ready`, `NoGPUNodes`                        | Healthy     |
| `ready`, `Reconciled`                        | Healthy     |
| `ready`, `NFDLabelsMissing`                  | Progressing |
| `notReady`, `OperandNotReady`                | Progressing |
| `notReady`, `ReconcileFailed`, Error `True`  | Degraded    |
| `notReady`, `ReconcileFailed`, Error `False` | Progressing |
| Error `True`, `ReconcileFailed`, any `state` | Degraded    |
| `ignored`                                    | Degraded    |
| any other `state`                            | Progressing |

"Any other state" includes `disabled`. Other reasons (`DriverNotReady`,
`NodeStatusExporterNotReady`, `PrerequisiteNotMet`) fall under `ready`
with an unlisted reason or `notReady` with an unlisted reason, both
Progressing. The Error check runs first, so it also fires when
`state` is unset.
A condition only counts toward Healthy when its `status` is `True`: a
`Ready` condition with status `False` and a matching reason stays
Progressing. Check a row with `argocd admin settings
resource-overrides health`.

## RTX 4090

NVIDIA does not support the RTX 4090 for the GPU Operator: its
platform support page lists data-center, RTX PRO, A-series and T-series
GPUs, and an NVIDIA contributor states gaming cards are unsupported.
The R595 driver does list the GeForce RTX 4090 (PCI 10de:2684), and a
community report has it exposed as `nvidia.com/gpu`. Expect to run it
unsupported.

## Sources

- <https://github.com/NVIDIA/gpu-operator/tree/v26.7.3>
- <https://docs.nvidia.com/datacenter/cloud-native/openshift/latest/install-gpu-ocp.html>
- <https://docs.nvidia.com/datacenter/cloud-native/gpu-operator/26.7/platform-support.html>
- <https://github.com/NVIDIA/gpu-operator/issues/607#issuecomment-3523959981>
- <https://download.nvidia.com/XFree86/Linux-x86_64/595.58.03/README/supportedchips.html>
- <https://github.com/NVIDIA/gpu-operator/issues/1079>
