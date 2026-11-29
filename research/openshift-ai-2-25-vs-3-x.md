# OpenShift AI 2.25 vs 3.x for KServe inference

Research for issue #115 (child of #114). Question: for the
`rhods-operator` channels `stable-2.25` (2.25.8) and `stable-3.x`
(3.5.4) on OCP 4.22, what does KServe single-model serving need, which
deployment modes and runtimes ship, and how long is each line
supported?

Researched 2026-11-29. Sources are the live cluster catalog (read
only), the Red Hat Customer Portal, and the operator source at the
release tags. docs.redhat.com returns HTTP 403 to automated fetches.
Claims that rest only on a search-result summary of a docs.redhat.com
page are marked "(search summary)".

## Sources

- [C1] Live catalog: `kubectl get packagemanifest rhods-operator -n
  openshift-marketplace -o json` (channels, CSV annotations, owned
  CRDs, `relatedImages`, channel entries).
- [C2] Live catalog: `kubectl get packagemanifest -n
  openshift-marketplace -o json` filtered to the dependency operators
  in `redhat-operators`.
- [C3] Live cluster: `kubectl get nodes`, `kubectl get
  subscriptions.operators.coreos.com -A`, `kubectl get crd`.
- [L1] Lifecycle policy:
  <https://access.redhat.com/support/policy/updates/rhoai-sm/lifecycle>
- [L2] Lifecycle dates (Product Life Cycles API):
  <https://access.redhat.com/product-life-cycles/api/v1/products?name=Red%20Hat%20OpenShift%20AI%20Self-Managed>
- [S3] Supported configurations 3.x (3.4, 3.5), updated 2026:
  <https://access.redhat.com/articles/rhoai-supported-configs>
- [S2] Supported configurations 2.x (2.25), updated 2026-11-20:
  <https://access.redhat.com/kb/rhoai-supported-configs-2.x>
- [K1] Converting ModelMesh and Serverless InferenceServices to
  RawDeployment (Standard), updated 2026-03-30:
  <https://access.redhat.com/articles/7134025>
- [R1] 3.5 release notes, support removals (search summary):
  <https://docs.redhat.com/en/documentation/red_hat_openshift_ai_self-managed/3.5/html/release_notes/support-removals_relnotes>
- [I1] 3.5 install docs, requirements (search summary):
  <https://docs.redhat.com/en/documentation/red_hat_openshift_ai_self-managed/3.5/html/installing_and_uninstalling_openshift_ai_self-managed/installing-and-deploying-openshift-ai_install>
- [I2] ODH and RHOAI API conflict (search summary):
  <https://access.redhat.com/solutions/7084531>
- [G225] `red-hat-data-services/rhods-operator` at tag `rhoai-2.25.8`:
  <https://github.com/red-hat-data-services/rhods-operator/tree/rhoai-2.25.8>
- [G35] `red-hat-data-services/rhods-operator` at tag `rhoai-3.5.4`:
  <https://github.com/red-hat-data-services/rhods-operator/tree/rhoai-3.5.4>
- [GK35] KServe module operator, branch `rhoai-3.5`:
  <https://github.com/red-hat-data-services/kserve/tree/rhoai-3.5/kserve-module>
- [GM225] `odh-model-controller` runtimes, branch `rhoai-2.25`:
  <https://github.com/red-hat-data-services/odh-model-controller/tree/rhoai-2.25/config/runtimes>
- [GM35] `odh-model-controller` runtimes, branch `rhoai-3.5`:
  <https://github.com/red-hat-data-services/odh-model-controller/tree/rhoai-3.5/config/runtimes>

## Catalog facts on this cluster

The OCP 4.22.17 catalog offers `rhods-operator` with default channel
`stable-3.x`, which currently resolves to `rhods-operator.3.5.4`. The
`stable-2.25`, `eus-2.25`, `stable` and `fast` channels all resolve to
`2.25.8`. There are also pinned `stable-3.5` and `eus-3.5` channels
(3.5.4), a floating `fast-3.x` (3.3.1), and `beta` (3.6.0-ea.2) [C1].

There is no OLM upgrade edge from 2.25 into `stable-3.x`. Its entries
start at 3.3.0. The upgrade from 2.x goes through the
`support-required-upgrade` (3.3.x) and `support-required-upgrade-3.5`
channels [C1]. Red Hat says ModelMesh and Serverless InferenceServices
"must" be migrated to RawDeployment on 2.25 before the upgrade to 3.3
[K1]. The 3.2 release notes say 3.0 was for new installs only, with
no upgrade from 2.25 (search summary).

## Supported OpenShift versions

- 2.25: x86_64 and aarch64 on OCP 4.16 to 4.20. Neither 4.21 nor 4.22
  is listed [S2]. 2.25.8 is installable from the 4.22 catalog [C1],
  but that combination is outside the published support matrix.
- 3.4 and 3.5: OCP "4.19.9+, 4.20, 4.21, 4.22" [S3]. llm-d needs OCP
  4.20 or later [S3].

## Dependent operators for KServe single-model serving

### 2.25

KServe has two modes in 2.25, selected by
`kserve.defaultDeploymentMode` (`Serverless` or `RawDeployment`). The
field doc says Serverless "requires Serverless and ServiceMesh
operators configured as dependencies". If the field is empty and
`kserve.serving` is Managed, the default is Serverless
([kserve_types.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-2.25.8/api/components/v1alpha1/kserve_types.go),
[kserve_controller_actions.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-2.25.8/internal/controller/components/kserve/kserve_controller_actions.go)).

- Serverless mode (`kserve.serving.managementState: Managed`): the
  operator checks for the `servicemeshoperator` (OSSM 2.x) and
  `serverless-operator` operators. It also requires DSCI
  `serviceMesh.managementState: Managed` and a ready Service Mesh
  capability. Otherwise it stops with an error
  (`checkPreConditions` in
  [kserve_controller_actions.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-2.25.8/internal/controller/components/kserve/kserve_controller_actions.go);
  names in
  [kserve.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-2.25.8/internal/controller/components/kserve/kserve.go)).
  OSSM 3 is not supported on 2.25 [S2].
- Authorino: the operator looks for an `authorino-operator`
  subscription. Without it, the Service Mesh auth resources are
  removed ([kserve_controller_actions.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-2.25.8/internal/controller/components/kserve/kserve_controller_actions.go),
  `cleanUpTemplatedResources`). Authorino is "the only Red Hat
  Connectivity Link component that is supported" on 2.x [S2].
- RawDeployment mode (`kserve.serving.managementState: Removed`): the
  Serverless and Service Mesh checks are skipped. With Serving Removed,
  "Kserve will default to RawDeployment". Setting
  `defaultDeploymentMode: Serverless` with Serving Removed is rejected
  ([kserve_controller_actions.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-2.25.8/internal/controller/components/kserve/kserve_controller_actions.go),
  `customizeKserveConfigMap`). No dependent operator is required for
  this path.
- Gotcha: on 2.25 the operator auto-creates a default DSCI with
  `serviceMesh.managementState: "Managed"`, unless the
  `DISABLE_DSC_CONFIG` env var is set on the operator
  ([upgrade.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-2.25.8/pkg/upgrade/upgrade.go)
  `CreateDefaultDSCI`,
  [main.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-2.25.8/cmd/main.go)).
  The CRD default for the field is `Removed`
  ([servicemesh_types.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-2.25.8/api/infrastructure/v1/servicemesh_types.go)).
  A declarative RawDeployment-only setup has to either disable
  auto-creation or own the DSCI and set `serviceMesh` to `Removed`.

### 3.5

- The KServe module operator's dependency list, on OCP, contains only
  optional, group-condition checks
  ([dependencies.go](https://github.com/red-hat-data-services/kserve/blob/rhoai-3.5/kserve-module/pkg/kservemodule/dependencies.go)):
  - `rhcl-operator` (Red Hat Connectivity Link) and
    `openshift-cert-manager-operator`, for
    `KserveLLMInferenceServiceDependencies` (llm-d).
  - `leader-worker-set` and RHCL, for
    `KserveLLMInferenceServiceWideEPDependencies` (wide expert
    parallelism).
  - `openshift-custom-metrics-autoscaler-operator`, only when the
    workload-variant-autoscaler is enabled.
  - All of these use `availSeverityNone`, which in the code's words
    means "failures are not reported to DependenciesAvailable". A
    plain `InferenceService` in Standard mode therefore needs none of
    them.
- The Istio and cert-manager CRD checks in that file apply only to
  non-OCP ("xks") platforms [GK35].
- There is no Serverless or ModelMesh dependency. The DSC v2 field
  doc says "Only RawDeployment mode is supported"
  ([datasciencecluster_types.go v2](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/api/datasciencecluster/v2/datasciencecluster_types.go)).
  The upgrade code skips Serverless InferenceServices because
  "Serverless mode not supported in RHOAI 3.x"
  ([upgrade.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/pkg/upgrade/upgrade.go)).
- The 3.x supported-config page lists Service Mesh, Kueue, NFD,
  cert-manager, Connectivity Link and Leader Worker Set as
  dependencies, without versions. It says LWS is "required for
  Distributed Inference with llm-d". RHCL is included in AI SKUs only
  for Models-as-a-Service. Serverless and Authorino are not mentioned
  [S3].
- 3.x adds a `GatewayConfig` CR (`services.platform.opendatahub.io`)
  for platform ingress and auth, with `ingressMode` `OcpRoute`
  (default) or `LoadBalancer`
  ([gateway_types.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/api/services/v1alpha1/gateway_types.go)).
  This research did not confirm how OSSM 3 / Gateway API fits under
  the dashboard path on OCP. It is not a KServe Standard-mode
  prerequisite in the dependency code above.

### Dependency operator versions in this catalog

From `redhat-operators` on 4.22 [C2]:

- `servicemeshoperator` 2.6.17 and `servicemeshoperator3` 3.5.0
- `serverless-operator` 1.37.3
- `authorino-operator` 1.4.4
- `openshift-cert-manager-operator` 1.20.1
- `leader-worker-set` 1.0.1
- `rhcl-operator` 1.4.3
- `kueue-operator` 1.5.0
- `nfd` 4.22.0

## KServe deployment modes

- 2.25: Serverless (Knative, the "advanced" mode) and RawDeployment
  ("standard"). The ModelMesh multi-model platform is still present
  [S2][G225]. Serverless is deprecated from 2.25, and ModelMesh since
  2.19 ([R1], search summary).
- 3.x: RawDeployment (UI: Standard) only for `InferenceService`
  [G35][K1]. It also offers `LLMInferenceService` (llm-d, GA on x86
  and ARM in 3.5) [S3]. ModelMesh and Serverless are gone: the 3.x
  CSV has no `modelmeshservings` CRD and no ModelMesh images, while
  the 2.25 CSV has both [C1].

## ServingRuntimes that ship

Templates are OpenShift `Template` objects that odh-model-controller
installs for the dashboard. In GitOps you would declare the
`ServingRuntime` itself in the model namespace.

### 2.25 [GM225]

- Templates: `caikit-standalone`, `caikit-tgis`, `hf-detector`,
  `ovms-kserve`, `ovms-mm` (ModelMesh), `vllm-cpu`, `vllm-cuda`,
  `vllm-multinode`, `vllm-rocm`, `vllm-spyre`.
- `vllm-cpu` is labelled "vLLM CPU (ppc64le/s390x) ServingRuntime for
  KServe ... (ppc64le/s390x architectures only)", with runtime version
  `v0.10.1.1.6`
  ([vllm-cpu-template.yaml](https://github.com/red-hat-data-services/odh-model-controller/blob/rhoai-2.25/config/runtimes/vllm-cpu-template.yaml)).
  [S2] likewise documents the CPU runtime only for IBM Power and
  IBM Z.
- CPU-capable on x86: OpenVINO Model Server ("Raw and serverless",
  ModelMesh too) [S2]. Caikit standalone and Caikit-TGIS also ship
  [S2]. This research did not verify their CPU suitability for LLMs.
- GPU: vLLM NVIDIA GPU ("Raw and serverless"), vLLM version
  v0.10.1.1 for CUDA [S2]. Images `rhoai/odh-vllm-cuda-rhel9` and
  `rhaiis/vllm-cuda-rhel9` are in `relatedImages` [C1].
- Tested and verified (not supported) runtimes: NVIDIA Triton, Seldon
  MLServer [S2].

### 3.5 [GM35]

- Templates: `ovms-kserve`, `mlserver`, `mlserver-cuda`,
  `hf-detector`, `autogluon`, and under `vllm/`: `vllm-cpu`,
  `vllm-cpu-x86`, `vllm-cuda`, `vllm-gaudi`, `vllm-multinode`,
  `vllm-rocm`, `vllm-spyre-{x86,ppc64le,s390x}`.
- `vllm-cpu-x86` is displayed as "vLLM CPU (x86) ServingRuntime for
  KServe - Tech Preview", with runtime version `v0.24.0`
  ([vllm-cpu-x86-template.yaml](https://github.com/red-hat-data-services/odh-model-controller/blob/rhoai-3.5/config/runtimes/vllm/vllm-cpu-x86-template.yaml)).
  The supported runtime "vLLM CPU" covers ARM, IBM Power and IBM Z
  only, not x86 [S3]. On x86 CPU, vLLM is therefore Technology
  Preview in 3.5.
- Supported and CPU-capable on x86: OpenVINO Model Server ("optimized
  for Intel architectures", Raw) and MLServer (CPU: scikit-learn,
  XGBoost, LightGBM, ONNX) [S3]. AutoGluon is Technology Preview
  [S3].
- GPU: vLLM NVIDIA GPU, MLServer NVIDIA GPU (ONNX) [S3]. Images
  `rhaii/vllm-cuda-rhel9` (plus `rhaii-fast/` variants) and
  `rhoai/odh-mlserver-cuda-rhel9` are in `relatedImages` [C1]. The
  KServe module lists `RELATED_IMAGE_RHAII_VLLM_CPU_IMAGE` and
  `..._CUDA_IMAGE` with `FAST_1`/`FAST_2` variants
  ([handler.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/internal/controller/modules/kserve/handler.go)).
- Caikit, Caikit-TGIS and TGIS are not in the 3.5 templates or
  `relatedImages` [GM35][C1].
- KServe version: 0.19.0 in 3.5, 0.17.0 in 3.4 [S3].

## Support lifecycle

Policy [L1]: GA releases get 7 months of full support. EUS releases
get 7 months of full support plus 11 months of Extended Update
Support. 2.25 is an EUS release. The `eus-x.y` channels give up to
9 months to plan the move to the next EUS.

Dates [L2]:

- 2.25: GA 2025-10-23. Full support to 2026-05-25. EUS 2026-05-26 to
  2027-04-26. As of 2026-11-29 it is in its EUS phase.
- 3.5: GA 2026-08-27. Full support to 2027-03-29. EUS 2027-03-30 to
  2028-02-28. It is the 3.x EUS line, matching the `eus-3.5` channel
  [C1].
- 3.3 and 3.4 are already end of life [L2].

`stable-3.x` is a floating channel. It will move to 3.6 when that goes
GA (3.6.0-ea.2 is in `beta` today) [C1]. `stable-3.5` and `eus-3.5`
pin the minor version.

## DataScienceCluster and DSCInitialization API

- 2.25 CSV owns `DataScienceCluster` and `DSCInitialization` at `v1`
  only. Its initialization resource is a v1 DSC [C1].
- 3.5 CSV owns both `v1` and `v2`, with conversion code
  (`datasciencecluster_conversion.go`,
  `dscinitialization_conversion.go`). Its alm-examples and
  initialization resource are v2 [C1][G35].
- DSC v1 (2.25) components: `codeflare`, `dashboard`,
  `datasciencepipelines`, `feastoperator`, `kserve`, `kueue`,
  `llamastackoperator`, `modelmeshserving`, `modelregistry`, `ray`,
  `trainingoperator`, `trustyai`, `workbenches` [C1]. `kserve` has
  `serving` (Knative), `defaultDeploymentMode`,
  `rawDeploymentServiceConfig` and `nim`
  ([kserve_types.go 2.25](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-2.25.8/api/components/v1alpha1/kserve_types.go)).
- DSC v2 (3.5) components: `dashboard`, `workbenches`, `aipipelines`
  (renamed from `datasciencepipelines`), `kserve`, `kueue`, `ray`,
  `trustyai`, `modelregistry`, `trainingoperator`, `feastoperator`,
  `llamastackoperator` (deprecated for `ogx`), `ogx`,
  `mlflowoperator`, `trainer`, `sparkoperator`, `aigateway`,
  `mcplifecycleoperator`. `codeflare` and `modelmeshserving` are gone
  ([datasciencecluster_types.go v2](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/api/datasciencecluster/v2/datasciencecluster_types.go)).
- In v2, `kserve` drops `serving` and `defaultDeploymentMode`. It keeps
  `rawDeploymentServiceConfig` and `nim`, and adds `oauthProxy`,
  `wva`, `modelCache`, the `enableLLMInferenceService*` toggles, and a
  deprecated `modelsAsService`
  ([kserve_types.go 3.5](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/api/components/v1alpha1/kserve_types.go)).
  `managementState` accepts `Managed` or `Removed`
  ([common/types.go 3.5](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/api/common/types.go)).
- DSCI v2 drops `serviceMesh`. It keeps `applicationsNamespace`
  (default `redhat-ods-applications`, immutable), `monitoring`,
  `trustedCABundle` and `devFlags`
  ([dscinitialization_types.rhoai.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/api/dscinitialization/v2/dscinitialization_types.rhoai.go)).
  DSCI v1 has `serviceMesh`, documented as "a mandatory prerequisite
  for single model serving (KServe)", which only holds for Serverless
  mode (see above)
  ([dscinitialization_types.go v1](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-2.25.8/api/dscinitialization/v1/dscinitialization_types.go)).
- In 3.5, KServe moved from an in-tree component to an out-of-tree
  "module operator" (`kserve-module-controller-manager`, image
  `odh-kserve-module-operator-rhel9`), driven by the same DSC field.
  The module is enabled only when `kserve.managementState ==
  Managed`, so an omitted or empty value means not installed
  ([handler.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/internal/controller/modules/kserve/handler.go)
  `IsEnabled`,
  [modules README](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/internal/controller/modules/README.md)).

### Minimal "KServe only" DSC

Both lines accept a DSC with every component `Removed` except
`kserve: Managed`. Nothing in the code reviewed makes KServe depend on
the dashboard or other components. On 2.25 you must also set
`kserve.serving.managementState: Removed` (RawDeployment) and DSCI
`serviceMesh.managementState: Removed`, or install OSSM 2 and
Serverless. On 3.5 a v2 DSC with `kserve: {managementState: Managed}`
is enough. Without the dashboard, ServingRuntimes have to be declared
directly, which suits GitOps anyway. The minimal DSC has not been
tested on this cluster.

## Cluster constraints found

- The repo already installs the community Open Data Hub operator
  `opendatahub-operator.v1.5.0` on the OCP cluster type
  (`okd/_start/values.yaml`, `opendatahubOperator.use: true`, not
  overridden in `values-ocp.yaml`). It is `Succeeded` and owns the
  `kfdefs`, `odhdashboardconfigs` and `odhapplications` CRDs [C3].
  Red Hat says ODH must not be installed on the same cluster as
  OpenShift AI because the APIs collide ([I1][I2], search summary).
  It would have to be removed first.
- Nodes: all amd64. Two schedulable workers, 4 CPU / 32 GiB and
  12 CPU / 64 GiB. Three tainted control-plane nodes [C3]. The install
  docs ask for at least two workers with 8 CPU / 32 GiB each ([I1],
  search summary). The 4-CPU worker is below that.
- Because the cluster is x86, the 2.25 `vllm-cpu` runtime (Power/Z
  only) does not apply. On 3.5, vLLM on CPU means the Tech Preview
  `vllm-cpu-x86` runtime.

## Comparison

| Aspect                     | 2.25 (2.25.8)                          | 3.x (3.5.4)                            |
| -------------------------- | -------------------------------------- | -------------------------------------- |
| OCP 4.22 supported         | No (4.16-4.20)                         | Yes (4.19.9+ to 4.22)                  |
| KServe modes               | Serverless (deprecated), RawDeployment | RawDeployment (Standard), llm-d        |
| ModelMesh                  | Yes (deprecated)                       | Removed                                |
| Deps for Raw ISVC          | None (set Serving + SM Removed)        | None                                   |
| Deps for Serverless        | OSSM 2, Serverless, Authorino          | n/a                                    |
| Deps for llm-d             | not researched                         | RHCL, cert-manager, LWS (wide EP)      |
| vLLM CPU on x86            | No (template is ppc64le/s390x)         | Tech Preview (`vllm-cpu-x86`, v0.24.0) |
| Other CPU runtimes         | OVMS, Caikit, Caikit-TGIS              | OVMS, MLServer, AutoGluon (TP)         |
| GPU runtime (NVIDIA)       | vLLM CUDA (v0.10.1.1)                  | vLLM CUDA, MLServer CUDA               |
| DSC / DSCI API             | v1 / v1 (has `serviceMesh`)            | v2 (serves v1), DSCI v2 no mesh        |
| Full support ends          | 2026-05-25 (passed)                    | 2027-03-29                             |
| EUS ends                   | 2027-04-26                             | 2028-02-28                             |
| Upgrade path to next line  | Support-required channel, migrate ISVC | `eus-3.5` to next EUS                  |

## Recommendation (input for the grilling ticket, not a decision)

The evidence points to 3.5, pinned through `eus-3.5` or `stable-3.5`
rather than the floating `stable-3.x`:

- 2.25 is not supported on OCP 4.22 [S2]. Its full support has ended
  [L2]. Its CPU LLM story on x86 is OVMS only, because vLLM CPU there
  is Power/Z only. Its future is a support-required migration to 3.x
  [C1][K1].
- 3.5 is supported on 4.22. It needs no Serverless, Service Mesh 2 or
  Authorino for a Standard-mode `InferenceService`. It ships an x86
  vLLM CPU runtime (Tech Preview), and its EUS runs to 2028-02 [S3][L2].
- For "any small model answering on CPU now", the production-closest
  options on 3.5 are:
  - OVMS (supported, Intel-optimized).
  - `vllm-cpu-x86` (Tech Preview, OpenAI-compatible).

  Later, with the RTX 4090: NFD, the NVIDIA GPU Operator and the
  supported `vllm-cuda` runtime.
- Preconditions either way: remove the community ODH v1.5.0 addon
  from the OCP cluster type, and accept the undersized 4-CPU worker
  for a PoC.

Open points to grill:

- `eus-3.5` vs `stable-3.5`: same CSVs today.
- OVMS vs Tech Preview vLLM CPU for the first model.
- Whether to keep the dashboard in the DSC.
- Whether the x86 vLLM CPU image needs AVX-512. Not verified. NFD is
  not installed, so CPU flags are unknown.
