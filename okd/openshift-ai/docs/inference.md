# Granite on CPU behind an authenticated Route

Chart `okd/openshift-ai-inference/`, Application
`okd-openshift-ai-inference` (sync wave 20, project `openshift-ai`,
OCP only). It serves Granite 3.2 2B Instruct on CPU through KServe and
exposes it on an HTTPS Route that needs a bearer token. Index and
platform: [../README.md](../README.md).

Sources, pinned in the README: "model controller" is
odh-model-controller at the rhoai-3.5 commit, "kserve" is the
red-hat-data-services kserve fork at rhoai-3.5, "catalog" is the Red Hat
Ecosystem Catalog.

## Application and namespace

| Setting                   | Value                                 | What and why                                                                                                                                                                                                 |
| ------------------------- | ------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| openshiftAiInference.use  | false (true on OCP)                   | `okd/_start/values.yaml`; `values-ocp.yaml` turns it on. OKD has no Red Hat catalog; `values-hcp.yaml` does not turn it on.                                                                                  |
| Application wave          | 20                                    | Orders creation after the operator (0) and the platform CRs (10); Argo CD does not wait for those Applications to be healthy. The InferenceService API guard and the retry cover CRDs that do not exist yet. |
| retry                     | 10 times, 30s doubling to 5m          | Same as `okd-openshift-ai-config`. Covers CRDs and a KServe webhook that are not there yet.                                                                                                                  |
| namespace                 | okd-openshift-ai-inference            | Matches the `openshift-ai` AppProject destination (exact name).                                                                                                                                              |
| Pod Security              | restricted on enforce, audit and warn | Least privilege; the predictor and modelcar containers pass it.                                                                                                                                              |
| scc.podSecurityLabelSync  | "false"                               | Keeps the labels above authoritative.                                                                                                                                                                        |
| opendatahub.io/dashboard  | "true"                                | Shows the namespace in the OpenShift AI dashboard.                                                                                                                                                           |
| modelmesh-enabled         | "false"                               | RawDeployment only, no ModelMesh.                                                                                                                                                                            |
| openshift.io/display-name | OpenShift AI inference                | Annotation, name in the dashboard.                                                                                                                                                                           |
| control-plane label       | never set                             | The KServe pod webhook skips namespaces that carry it, so the predictor pod would not be mutated (modelcar, storage).                                                                                        |

The labels and annotation come from `managedNamespaceMetadata`, which
the Application template emits only when
`argo.common.enableLabelManagement` is true (it is in the base
values), as for `okd-openshift-ai`.

AppProject `openshift-ai` lists the destination
`okd-openshift-ai-inference` and these namespaced kinds:
ServingRuntime and InferenceService (serving.kserve.io), ServiceAccount,
Role and RoleBinding (rbac.authorization.k8s.io), NetworkPolicy
(networking.k8s.io) and Job (batch, the smoke check). The Argo CD
application controller has the group `serving.kserve.io` in
`okd/openshift-gitops/clusterrole-openshift-gitops-openshift-gitops-argocd-application-controller.yaml`
(its own OpenShift AI rule, not the third party list), so the
controller can manage the InferenceService and the ServingRuntimes.
ServiceAccount, NetworkPolicy and Job come from the same file's
"Kubernetes resources" rule, Role and RoleBinding from the OpenShift
GitOps defaults. The controller also needs `get` on the
InferenceService because of the RBAC escalation check: the Role grants
that `get`, and the controller can only create a Role whose
permissions it holds.

## Instances

The chart serves any number of models of each type. `values.yaml` has
one block per type, `cpu` and `cuda`, each with three keys:

- `runtime.image`: the image of the type's ServingRuntime.
- `defaults`: the settings every instance of the type starts from.
- `instances`: a map from instance name to that instance's settings.

`routeTimeout` and `smokeCheck` are shared by every instance. The
ServingRuntime of a type renders when the type has at least one
instance. `values.yaml` defines one cpu instance,
`granite-3-2-2b-instruct`, and no cuda instance, so
`vllm-cuda-runtime` is not rendered.

The instance name is the key in `instances`. It is the InferenceService
name and the prefix of the predictor and client ServiceAccounts, the
Role, the RoleBinding and the smoke Job. It must be a DNS-1035 label of
at most 51 characters (the `-predictor` and `-smoke-check` suffixes keep
the derived names within 63) and unique across `cpu.instances` and
`cuda.instances`.

| Object                | Template                                 | Name                                        |
| --------------------- | ---------------------------------------- | ------------------------------------------- |
| ServingRuntime (cpu)  | `templates/cpu/servingruntime.yaml`      | `vllm-cpu-x86-runtime`                      |
| ServingRuntime (cuda) | `templates/cuda/servingruntime.yaml`     | `vllm-cuda-runtime`                         |
| InferenceService      | `templates/<type>/inferenceservice.yaml` | `<instance>`                                |
| ServiceAccounts       | `templates/serviceaccount.yaml`          | `<instance>-predictor`, `<instance>-client` |
| Role and RoleBinding  | `templates/role.yaml`                    | `<instance>-client`                         |
| Job                   | `templates/smoke-check-job.yaml`         | `<instance>-smoke-check`                    |
| NetworkPolicy (one)   | `templates/networkpolicy.yaml`           | `<release>-predictor-ingress`               |

The NetworkPolicy is one object for the release. Its name must not
change: Argo CD prunes before it creates, so a new name would delete
the live policy first and leave vLLM on 8080 open.

Under an instance, the `model` block holds:

| Key              | Required | What and why                                                                                                                         |
| ---------------- | -------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| model.storageUri | yes      | The modelcar image: an `oci://` URI pinned by digest (`@sha256:` and 64 hex digits), so a tag move cannot change the served weights. |
| model.name       | no       | The served model name, the `model` field of a request. Defaults to the instance name. Matches `^[A-Za-z0-9][A-Za-z0-9._/:-]*$`.      |

When `model.name` differs from the instance name, the
InferenceService adds `--served-model-name=<model.name>` to the model
args. KServe appends the InferenceService args after the runtime args,
so the flag overrides the runtime's `--served-model-name={{.Name}}`
(kserve `pkg/controller/v1beta1/inferenceservice/utils/utils.go`).
When the two are equal, no extra arg is rendered. The smoke Job sends
the served name as `MODEL`.

Every other key under an instance is a setting with the same name as
in the type's `defaults`: `maxModelLen`, `dtype`, `kvCacheSpace`,
`resources`, `tolerations`, `affinity` and the three probes for cpu;
`resources`, `tolerations`, `affinity` and the three probes for cuda.
Both types also take the optional `toolCallParser` and `maxNumSeqs`,
which have no default.
The effective settings are the type's `defaults` merged with the
instance, the instance winning. Maps merge deeply, so an instance can
override `resources.limits.cpu` alone. Lists replace, so an instance
`tolerations` replaces the default list. An empty value (`[]`, `{}`,
`""`, 0) in an instance does not override a non-empty default.

Two cpu instances can share a model and differ in settings:

```yaml
cpu:
  instances:
    granite-short:
      model:
        storageUri: oci://registry.redhat.io/rhai/modelcar-redhatai-granite-3-2-2b-instruct@sha256:5dc2d3ce89a18a59da87c0f3103bf939b13b38db550bfdd61ce3d1a5e3706117
      maxModelLen: 2048
    granite-long:
      model:
        name: granite
        storageUri: oci://registry.redhat.io/rhai/modelcar-redhatai-granite-3-2-2b-instruct@sha256:5dc2d3ce89a18a59da87c0f3103bf939b13b38db550bfdd61ce3d1a5e3706117
      maxModelLen: 16384
```

A CUDA instance sets the model and, if needed, the GPU settings
(`defaults.resources` is one `nvidia.com/gpu`):

```yaml
cuda:
  instances:
    my-gpu-model:
      model:
        storageUri: oci://registry.example.com/models/my-model@sha256:<digest>
      resources:
        limits:
          nvidia.com/gpu: "2"
```

The cuda InferenceService passes no `--max-model-len` or `--dtype`
and sets no `VLLM_CPU_KVCACHE_SPACE`; it keeps `VLLM_NO_USAGE_STATS`
and `DO_NOT_TRACK`. The GPU platform is in [gpu.md](gpu.md).

A `values-<type>.yaml` removes one base instance with
`<instance>: null` under `instances`, and a whole type with
`instances: null`. Only `null` removes instances: `{}` in an override
file merges into the base map and keeps the base instances. `instances`
is a map: any other non-null value fails the render ("remove
instances with null").

`defaults` takes no `model` key: the model is per instance.

`toolCallParser` is the name of a vLLM tool-call parser, for example
`granite`. When it is set, the InferenceService passes
`--enable-auto-tool-choice` and `--tool-call-parser=<value>` after the
other args; when it is absent or empty, neither flag is passed and the
model does not call tools. The granite instance sets `granite`. The
cuda InferenceService renders its `args` block when the served name
differs from the instance name, `toolCallParser` is set or
`maxNumSeqs` is set.

`maxNumSeqs` is a positive integer. When it is set, the
InferenceService passes `--max-num-seqs=<value>` after the served-name
arg and before the tool-call flags; when it is absent, vLLM's default
applies. The granite instance sets 2.

The rules live in `templates/_helpers.tpl`. `templates/validate.yaml`
and the InferenceService and smoke Job templates include them, and
they fail the render, naming the key path, when:

- an instance is not a map;
- an instance name is not a DNS-1035 label of at most 51 characters;
- an instance name is used in both `cpu.instances` and
  `cuda.instances`;
- `model.storageUri` is empty or not an `oci://` URI pinned by digest
  (`@sha256:` and 64 hex digits);
- `model.name` is empty or does not match the pattern above;
- `defaults` has a `model` key;
- a cpu instance's effective `maxModelLen` or `kvCacheSpace` is not a
  positive integer, or its `dtype` is not one of `auto`, `half`,
  `float16`, `bfloat16`, `float`, `float32`;
- an instance's effective `maxNumSeqs` is set and is not a positive
  integer;
- an instance's effective `toolCallParser` is set and is not a string
  matching `^[a-z0-9_-]+$`;
- `<type>.instances` is set and is not a map;
- the smoke check is enabled, an instance exists and
  `scripts/smoke-check.sh` is missing or empty.

## ServingRuntimes

`vllm-cpu-x86-runtime` renders when `cpu.instances` is not empty and
`vllm-cuda-runtime` when `cuda.instances` is not empty. `cuda.instances`
is empty, so `vllm-cuda-runtime` is not rendered. The images are
`cpu.runtime.image` and `cuda.runtime.image`. Every instance of a type
uses the type's one ServingRuntime.

Source: `config/runtimes/vllm/vllm-cpu-x86-template.yaml` and
`vllm-cuda-template.yaml` in odh-model-controller at rhoai-3.5. They
are OpenShift `Template` wrappers; the chart copies `objects[0]`, the
ServingRuntime. Name, annotations, labels (`opendatahub.io/dashboard`),
runtime-version `v0.24.0`, command, args, env and port are verbatim.

Differences from the templates, and nothing else:

| Field                         | Template                | Chart                                          |
| ----------------------------- | ----------------------- | ---------------------------------------------- |
| containers[0].image (cpu)     | `$(vllm-cpu-x86-image)` | `registry.redhat.io/rhaii/vllm-cpu-rhel9:3.5`  |
| containers[0].image (cuda)    | `$(vllm-cuda-image)`    | `registry.redhat.io/rhaii/vllm-cuda-rhel9:3.5` |
| containers[0].imagePullPolicy | not set                 | `Always`                                       |

The template image is a kustomize variable the operator fills from its
CSV at install, so the real image is not in git. The chart names the
GA `rhaii` repositories with stream tag `3.5` (catalog). The installed
`rhods-operator.3.5.4` CSV maps the CUDA template to
`registry.redhat.io/rhaii/vllm-cuda-rhel9` (by digest), the same
repository, but the CPU template to
`registry.redhat.io/rhoai/odh-vllm-cpu-rhel9` (by digest), a different
one from the chart's.

`--served-model-name={{.Name}}` is KServe's runtime-arg substitution,
not Helm. The chart escapes it (`{{ "{{.Name}}" }}`) so the rendered
manifest carries the literal and KServe fills in the InferenceService
name.

Tech Preview: the odh-model-controller Template calls the x86 CPU
runtime "Tech Preview" in its display name, and the support matrix
lists a vLLM CPU runtime only for ARM, IBM Power and IBM Z. Plan for no
production support.

Pinned model versus floating runtime: the model is pinned by digest, the
runtime by the tag `3.5`, with `imagePullPolicy: Always`. A pod restart
can pick up a newer 3.5 image, and a render does not show which one. Pin
the runtime by digest if that matters.

## InferenceService

One InferenceService per instance, named after the instance key. Unless
`model.name` is set, the instance name is also the served model name,
because KServe substitutes it into `--served-model-name`. The table
describes the cpu instance `granite-3-2-2b-instruct`; its settings come
from `cpu.defaults` and `cpu.instances.granite-3-2-2b-instruct`, with
the OCP values in `values-ocp.yaml`.

| Setting                                        | Value                                                                                              | What and why                                                                                                                                                                                  |
| ---------------------------------------------- | -------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| API guard                                      | `serving.kserve.io/v1beta1/InferenceService`                                                       | Does not render until Argo CD sees the CRD.                                                                                                                                                   |
| deploymentMode annotation                      | Standard                                                                                           | RawDeployment (`RawDeployment` is a deprecated alias in 3.5). No Knative, no ModelMesh. Source: kserve `constants.go`.                                                                        |
| label networking.kserve.io/visibility          | exposed                                                                                            | Makes odh-model-controller create the Route. Source: model controller `constants.go`.                                                                                                         |
| annotation security.opendatahub.io/enable-auth | "true"                                                                                             | Swaps the Service port 8080 for 8443 (kube-rbac-proxy), makes the Route reencrypt and binds `system:auth-delegator`. Source: model controller.                                                |
| annotation haproxy.router.openshift.io/timeout | 5m                                                                                                 | Copied to the Route. CPU generation is slow; the 30s default would cut responses.                                                                                                             |
| predictor.serviceAccountName                   | granite-3-2-2b-instruct-predictor                                                                  | Avoids the auth-delegator binding on `default`. Nothing creates it, so the chart does (see below).                                                                                            |
| predictor.deploymentStrategy                   | Recreate                                                                                           | One pod at a time: a rolling surge would run two 15Gi copies at once, so avoid that and keep spare capacity. Cost: downtime on each rollout while the model loads.                            |
| modelFormat / runtime                          | vLLM / vllm-cpu-x86-runtime                                                                        | Matches `supportedModelFormats` of the runtime (no version).                                                                                                                                  |
| storageUri                                     | `oci://registry.redhat.io/rhai/modelcar-redhatai-granite-3-2-2b-instruct@sha256:5dc2d3ce...706117` | Modelcar image, tag `3.0` in the catalog, pinned by manifest list digest (all four architectures). Needs the cluster pull secret for registry.redhat.io.                                      |
| CPU request = limit                            | 4 on OCP (base 6)                                                                                  | vLLM threads follow the CPU limit; equal values give Guaranteed QoS. The base value is 6; `values-ocp.yaml` sets 4 because no OCP node has 6 CPUs free. Expect slower generation than with 6. |
| memory request = limit                         | 15Gi                                                                                               | About 5 GiB of BF16 weights plus 4 GiB KV cache plus headroom. Measured on OCP on 2026-11-30: 10949Mi, which leaves about 4Gi spare.                                                          |
| `--max-model-len`                              | The granite instance sets 4096 (default 8192)                                                      | Bounds KV cache use. Prefill runs at about 10 tokens/s, so prompts above about 2700 tokens miss the Route's 300 s limit. 4096 adds room for output: 320 MiB of cache at 80 KiB per token.     |
| `--max-num-seqs`                               | 2 (from `maxNumSeqs`)                                                                              | Caps the requests vLLM runs in parallel. On 4 CPUs more parallel requests only split the same throughput, so the granite instance sets 2. Unset, vLLM uses its default.                       |
| `--enable-auto-tool-choice`                    | set when `toolCallParser` is set                                                                   | Lets the model answer with tool calls; vLLM loads the parser only when this flag is present. Source: vLLM tool-calling docs.                                                                  |
| `--tool-call-parser`                           | granite                                                                                            | Parser for Granite 3.x tool calls, from `toolCallParser`. Source: vLLM tool-calling docs; the parser ships in the 3.5 CPU image.                                                              |
| `--dtype`                                      | bfloat16                                                                                           | The checkpoint's native type.                                                                                                                                                                 |
| `VLLM_CPU_KVCACHE_SPACE`                       | "4" (GiB)                                                                                          | KV cache size on CPU. A string, as env values must be.                                                                                                                                        |
| `VLLM_NO_USAGE_STATS`                          | "1"                                                                                                | Turns off vLLM usage reporting to https://stats.vllm.ai, which upstream sends at startup and every 10 minutes by default. No usage data leaves the cluster. Hardcoded in the template.        |
| `DO_NOT_TRACK`                                 | "1"                                                                                                | The generic opt-out vLLM also honours, set together with `VLLM_NO_USAGE_STATS` for the same reason: no usage data leaves the cluster. Hardcoded in the template.                              |
| `HF_HUB_OFFLINE`                               | "1"                                                                                                | Models load from the modelcar at /mnt/models, so nothing needs the Hugging Face Hub; behind the egress policy a Hub lookup fails at once instead of hanging. Hardcoded in the template.       |
| `TRANSFORMERS_OFFLINE`                         | "1"                                                                                                | Same as `HF_HUB_OFFLINE`, for the transformers library. Hardcoded in the template.                                                                                                            |
| `VLLM_CPU_OMP_THREADS_BIND`                    | unset (auto)                                                                                       | Lets vLLM pick; pinning needs knowledge of the node topology.                                                                                                                                 |
| startupProbe                                   | HTTP /health 8080, every 10s, 90 failures, timeout 5s                                              | Up to 15 minutes after the container starts to load the model and warm up.                                                                                                                    |
| readinessProbe                                 | HTTP /health 8080, every 10s, timeout 5s                                                           | Takes the pod out of the Service when vLLM stops answering.                                                                                                                                   |
| livenessProbe                                  | HTTP /health 8080, every 30s, 3 failures, timeout 5s                                               | Restarts a hung vLLM; slower than readiness to avoid restarts under load.                                                                                                                     |
| predictor.tolerations                          | OCP: `node-role.kubernetes.io/master` Exists NoSchedule; base: none                                | Allows the pod on the control-plane nodes, which have the free CPU the workers lack. Allows, does not force: see affinity. Set in `values-ocp.yaml`.                                          |
| affinity                                       | OCP: preferred, weight 100, `node-role.kubernetes.io/master` DoesNotExist; base: none              | Workers first, masters as the fallback. Preferred, not required, so the pod still schedules when no worker fits. Set in `values-ocp.yaml`.                                                    |
| nodeSelector, PriorityClass                    | none                                                                                               | Runs on any node it tolerates; no GPU or labelled node needed. The pod keeps priority 0, so system-critical pods can preempt it.                                                              |
| SYS_NICE, unconfined seccomp                   | not added                                                                                          | Keeps `restricted`. vLLM logs `get_mempolicy` warnings; they are expected.                                                                                                                    |

Keep a single replica: do not raise `maxReplicas`, because more
replicas would land on the control-plane nodes.

The probes hit 8080 directly, not the proxy, so they need no token.
The kube-rbac-proxy sidecar is injected by KServe into every raw
predictor Deployment; the annotation controls the Service port, the
Route TLS mode and the auth-delegator binding.

Sources: kserve `reconcilers/deployment/deployment_reconciler.go`,
`service_reconciler_odh.go`, model controller
`kserve_raw_route_reconciler.go` and `constants.go`; model details from
the catalog.

Granite is "Validated on RHOAI 3.4.2" in the catalog
(`validated_text: Validated on RHOAI: 3.4.2 / RHAIIS: 3.5.0`), not on
3.5.

### Measured performance

Measured on 2026-12-04 on worker2 for `granite-3-2-2b-instruct` with
4 CPUs, dtype bfloat16, a 4 GiB KV cache and vLLM 0.24.0+rhaiv.17. The
node reports Intel CPU family 6 model 166 (NFD labels) with AVX2 and
no AVX-512, AVX512_BF16 or AMX. The requests were streaming chat
completions at temperature 0, sent one at a time to `localhost:8080`
inside the predictor pod.

| Prompt tokens | Time to first token | Prefill          | Decode       |
| ------------- | ------------------- | ---------------- | ------------ |
| 1011          | 93.5 s              | 10.8 tokens/s    | 3.3 tokens/s |
| 4146          | 456 s               | 9.1 tokens/s     | 3.1 tokens/s |
| about 10000   | over 20 min         | under 8 tokens/s | none         |

The router timeout (`routeTimeout`, 5m) counts idle time. A streamed
response keeps the connection open once tokens flow, but the first
token must arrive within 300 s, so a prompt above about 2700 tokens
fails through the Route. Callers inside the cluster are not bound by
the Route. The smoke check, for example, has its own 120 s limit.

## Access

| Resource                          | What and why                                                                                                          |
| --------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| ServiceAccount `<isvc>-predictor` | Runs the predictor pods. Declared in the chart because KServe and the model controller do not create it.              |
| ServiceAccount `<isvc>-client`    | The caller identity. No token Secret is created.                                                                      |
| Role `<isvc>-client`              | `get` on `inferenceservices` (serving.kserve.io) with `resourceNames: [<isvc>]`. This is what kube-rbac-proxy checks. |
| RoleBinding `<isvc>-client`       | Binds the Role to the client ServiceAccount only. No human or group is bound.                                         |

Grant a person or group access by adding their own RoleBinding to the
same Role; nothing here does it.

kube-rbac-proxy runs a TokenReview on the bearer token and a
SubjectAccessReview for `get` on that one InferenceService. No token
gives 401; a valid token without `get` gives 403.

Anyone with `get` on the InferenceService passes the check:
cluster-admins, the Argo CD application controller and the aggregated
view, edit and admin roles, as well as the client ServiceAccount. List
them with:

```shell
oc adm policy who-can get inferenceservices.serving.kserve.io \
  -n okd-openshift-ai-inference
```

## NetworkPolicy

Two policies for the release, `<release>-predictor-ingress` and
`<release>-predictor-egress` (on OCP
`okd-openshift-ai-inference-predictor-ingress` and
`okd-openshift-ai-inference-predictor-egress`, from the Application's
`releaseName`). Both select the predictor pods of every instance with
`serving.kserve.io/inferenceservice In [<instance>, ...]` (all
instance names of both types, sorted). The ingress policy allows
ingress on TCP 8443 from any source, and a second rule that allows
TCP 8080 only from namespaces labelled
`network.openshift.io/policy-group: monitoring`.
On OCP 4.22 those are `openshift-monitoring` and
`openshift-user-workload-monitoring`; list them with
`oc get ns -l network.openshift.io/policy-group=monitoring`. No other
pod network traffic reaches the pod, so vLLM on 8080 is not reachable
from pods outside the monitoring namespaces.
Host-network pods on the same node may still reach it, because
NetworkPolicy does not reliably apply to them. Any source on 8443 is
deliberate: the router and in-cluster callers both arrive on 8443 and
kube-rbac-proxy authenticates them.

The 8080 rule exists for metrics. KServe creates the ServiceMonitor
`<isvc>-metrics` in the model namespace; it scrapes the Service
`<isvc>-metrics` on port 8080, path `/metrics`, over http, and
user-workload monitoring runs the scrape. NetworkPolicy works per port,
not per path, so pods in those namespaces can also reach the
unauthenticated vLLM API on 8080 (the ServingRuntime starts vLLM without
`--api-key`). Unlike `cluster-addons/grafana-operator`, which also
renders a default-deny policy for Ingress and Egress, this chart has no
default-deny: only the predictor pods are restricted.
Kubelet probes come from the node and are normally not blocked.

The egress policy allows only DNS and the API server:

| Destination | Namespace and pods                                               | Ports                | Why                                                                 |
| ----------- | ---------------------------------------------------------------- | -------------------- | ------------------------------------------------------------------- |
| DNS         | namespace `openshift-dns`                                        | 53 and 5353, TCP/UDP | Name resolution.                                                    |
| API server  | `openshift-kube-apiserver`, pods `app: openshift-kube-apiserver` | 6443, TCP            | kube-rbac-proxy calls the TokenReview and SubjectAccessReview APIs. |

vLLM loads the model from the modelcar volume (`/mnt/models`) and sets
`VLLM_NO_USAGE_STATS=1`, so it needs no other egress. The smoke Job
pod does not carry the `serving.kserve.io/inferenceservice` label, so
neither policy selects it.

The policy applies to the whole pod and kube-rbac-proxy needs the API
server, so it does not stop a caller's token that reaches the
predictor from being used against the API server from inside the pod.
DNS queries also resolve external names through `openshift-dns`. The
policy closes every other destination. Callers therefore use a
dedicated low-privilege ServiceAccount with a short token, as in
Calling the model.

### Metrics

User-workload monitoring is on, and it scrapes vLLM through the
ServiceMonitor `<isvc>-metrics` that KServe creates (label
`monitoring.opendatahub.io/scrape: "true"`). The OpenShift AI
dashboard reads model metrics from the cluster Thanos querier.
DSCInitialization monitoring is Removed, so OpenShift AI's own
observability stack is not deployed.

### Alerts

`templates/prometheusrule.yaml` renders one PrometheusRule,
`<release>-alerts`, with the group `openshift-ai-inference.rules`. It
renders when `alerts.enabled` is true, at least one instance exists
and the cluster serves `monitoring.coreos.com/v1/PrometheusRule`.
User-workload Thanos Ruler evaluates the rules, and the alerts go to
the platform Alertmanager. All four are `severity: warning`. The
`openshift-ai` AppProject lists PrometheusRule in its
namespaceResourceWhitelist.

| Alert                      | Fires when                                                                                        | For | Why                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| -------------------------- | ------------------------------------------------------------------------------------------------- | --- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| InferenceMetricsDown       | Per instance, no `up == 1` series for job `<instance>-metrics`.                                   | 20m | The startupProbe allows up to 15m after the container starts; the old pod's termination and the image pulls come on top, so a normal rollout does not fire. The rest are blind without the target.                                                                                                                                                                                                                                                           |
| InferenceRequestsQueued    | `vllm:num_requests_waiting` is above 0.                                                           | 10m | Requests wait when the scheduler cannot admit them (KV cache, maximum number of sequences or per-step token budget). A short wait is normal; waiting for 10m means callers queue.                                                                                                                                                                                                                                                                            |
| InferenceKVCacheNearlyFull | `vllm:kv_cache_usage_perc` is above `alerts.kvCacheUsage`.                                        | 10m | A full KV cache stalls new requests.                                                                                                                                                                                                                                                                                                                                                                                                                         |
| InferenceSlowFirstToken    | The p95 of `vllm:time_to_first_token_seconds` over 15m is above `alerts.timeToFirstTokenSeconds`. | 15m | Callers wait too long for the first token. The histogram has buckets at 80, 160 and 640 s, so a threshold of 160 fires when more than 5% of first tokens in 15m took over 160 s. Requests cut off before their first token, for example by the router at 300 s, are not counted in vLLM's request counters or this histogram. With no traffic the rate is 0 and `histogram_quantile` returns NaN, so the comparison is false and it does not fire when idle. |

| Setting                        | Value | What and why                                                                                                                                                                                                                                                               |
| ------------------------------ | ----- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| alerts.enabled                 | true  | Renders the PrometheusRule.                                                                                                                                                                                                                                                |
| alerts.kvCacheUsage            | 0.9   | Fraction (0-1] of the KV cache in use. A number with 0 < x <= 1; the render fails otherwise.                                                                                                                                                                               |
| alerts.timeToFirstTokenSeconds | 160   | p95 time to first token. The histogram has buckets at 80, 160 and 640 s, so 160 fires when more than 5% of first tokens in 15m took over 160 s. Requests cut off before their first token are not counted in vLLM's request counters or this histogram. A positive number. |

## Smoke check

A PostSync hook Job per instance, `<isvc>-smoke-check`
(`templates/smoke-check-job.yaml`), sends one real chat request as the
client ServiceAccount through kube-rbac-proxy on 8443. A green
`okd-openshift-ai-inference` therefore means the model answers, not
only that the objects exist. The script is
`scripts/smoke-check.sh`; the template passes it to `bash -c` with
`.Files.Get`, as `okd/csr-auto-approver` does. It reads `MODEL` (the
served model name) and `URL` (the full chat completions URL) from the
environment and fails if either is unset. Check it with
`shellcheck okd/openshift-ai-inference/scripts/smoke-check.sh`.
Source: Argo CD resource hooks,
https://argo-cd.readthedocs.io/en/stable/user-guide/resource_hooks/

| Setting                   | Value                                                                                                   | What and why                                                                                                              |
| ------------------------- | ------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| Hook                      | PostSync Job                                                                                            | Runs after every sync, once the resources are applied.                                                                    |
| Guard                     | `smokeCheck.enabled`, the type's `use` and `serving.kserve.io/v1beta1/InferenceService`                 | Same API guard as the InferenceService. `smokeCheck.enabled: false` renders no Job.                                       |
| Script                    | `scripts/smoke-check.sh`, env `MODEL` and `URL`                                                         | Kept as a file so `shellcheck` can check it.                                                                              |
| Delete policy             | `BeforeHookCreation,HookSucceeded`                                                                      | The Job is deleted when it succeeds and replaced before the next run. A failed Job stays so its log can be read.          |
| Image                     | `registry.access.redhat.com/ubi9/ubi`, tag `"9.9"`, `Always`                                            | Has bash, curl and python3. A `repository` and quoted `tag` map in the base values so Dependabot can read it.             |
| ServiceAccount            | `<isvc>-client`, automounted token                                                                      | The caller identity kube-rbac-proxy is meant to accept; the check proves its Role binding works.                          |
| CA                        | `service-ca.crt` from the token volume                                                                  | Verifies the predictor Service certificate. No `-k`.                                                                      |
| URL                       | the `URL` env, `https://<isvc>-predictor.<ns>.svc:8443/v1/chat/completions`                             | The internal Service on the kube-rbac-proxy port, not the Route, so it checks the model and the proxy but not the router. |
| Request                   | "Reply with the single word OK.", `max_tokens: 16`, `temperature: 0`                                    | Short and deterministic, so it is fast on CPU and the answer is stable.                                                   |
| model                     | the `MODEL` env, the type's `name` value                                                                | vLLM runs with `--served-model-name={{.Name}}`, so the model name is the InferenceService name.                           |
| Pass                      | HTTP 200 and `\bok\b` (case-insensitive) in `choices[0].message.content`                                | Proves a real completion, not just an open port.                                                                          |
| On failure                | HTTP failures print the status and body; curl failures (timeout, TLS, refused) print the curl exit code | The Job log shows why.                                                                                                    |
| curl --max-time           | 120                                                                                                     | CPU generation is slow; stops a hung request before the Job deadline.                                                     |
| backoffLimit              | 2                                                                                                       | Pod retries inside the Job for a transient error. No hook-specific retry beyond this.                                     |
| activeDeadlineSeconds     | 600                                                                                                     | Upper bound for the whole Job.                                                                                            |
| Pod securityContext       | `runAsNonRoot`, seccomp `RuntimeDefault`, no UID or fsGroup                                             | Passes `restricted`. The OpenShift SCC assigns the UID.                                                                   |
| Container securityContext | no privilege escalation, drop `ALL`                                                                     | Passes `restricted`.                                                                                                      |
| Resources                 | requests 10m / 32Mi, limits 100m / 64Mi                                                                 | A curl and a short python script need little.                                                                             |

A failed Job's pods are kept for `oc logs` (up to 3 with backoffLimit
2). Their bound token stays valid while they exist. It grants calling
this model, plus the default system:serviceaccounts permissions every
ServiceAccount token carries. Failed pods stay until the next sync,
because BeforeHookCreation runs only then, including after the
retries are used up.

The Job runs on every sync, including selfHeal syncs. A commit that
changes only the hook (the Job) does not trigger an auto-sync, because
a hook is not part of the diff. The smoke check then runs on the next
sync that has a diff, or on a manual sync. A failure fails
the sync; read the status and body with

```shell
oc -n okd-openshift-ai-inference logs job/<isvc>-smoke-check
```

The Application retry reruns a failed hook. A successful Job is
deleted. To turn the check off, set `smokeCheck.enabled: false`.
Ingress on 8443 is open to any source, so the NetworkPolicy needs no
change for the Job.

## Predictor on control-plane nodes

On OCP the predictor tolerates the master taint and prefers workers,
so it may run on a control-plane node. Every cpu instance inherits
the master toleration, the affinity and the CPU and memory from
`cpu.defaults` in `values-ocp.yaml`, so each added cpu instance can
land on a control-plane node and adds its own 4 CPUs and 15Gi there.

Blast radius: everyone with `get` on the InferenceService can send
input that vLLM, torch and tokenizers parse, and the runtime image is
a floating 3.5 tag. An escape from the container on a master reaches
etcd data and the control-plane certificates. Keep the runtime
patched.

Control-plane availability: the pod can keep 4 CPUs busy next to etcd.
On OCP the etcd and kube-apiserver static pods use priorityClassName
system-node-critical (openshift/cluster-etcd-operator,
bindata/etcd/pod.gotpl.yaml; openshift/cluster-kube-apiserver-operator,
bindata/assets/kube-apiserver/pod.yaml). The kubelet gives
node-critical static pods oom_score_adj -997, the same as a Guaranteed
pod (kubernetes/kubernetes, pkg/kubelet/qos/policy.go,
GetContainerOOMScoreAdjust). So the predictor does not outrank them.
At equal score the kernel picks the largest memory user, which is
likely the predictor itself. If it overruns, its own 15Gi cgroup limit
OOM-kills it first. Under node memory pressure it does outrank the
Burstable non-static control-plane pods on that master (operators and
other control-plane Deployments).

Mitigations in place:

- Pod Security restricted and SCC restricted-v2.
- Priority 0, so system-critical pods can preempt it.
- A single replica: keep it so. The chart sets neither minReplicas nor
  maxReplicas, so raising either needs a template change.
- Workers preferred over masters. The affinity is
  IgnoredDuringExecution and there is no descheduler, so a pod that
  landed on a master stays there until the next rollout or restart.

The egress NetworkPolicy limits the predictor pods to DNS and the API
server (see NetworkPolicy above).

## Calling the model

Mint a short-lived token and call the Route. The Route host is in
`oc get route -n okd-openshift-ai-inference`.

```shell
TOKEN=$(oc create token granite-3-2-2b-instruct-client \
  -n okd-openshift-ai-inference --duration=1h)
HOST=$(oc get route granite-3-2-2b-instruct \
  -n okd-openshift-ai-inference -o jsonpath='{.spec.host}')
curl --cacert ingress-ca.crt -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"model":"granite-3-2-2b-instruct","prompt":"Hello","max_tokens":16}' \
  "https://$HOST/v1/completions"
```

Without the header the answer is 401. Never use `-k`: trust the
ingress CA instead. Save it as `ingress-ca.crt` with

```shell
oc -n openshift-config-managed get configmap default-ingress-cert \
  -o jsonpath='{.data.ca-bundle\.crt}' > ingress-ca.crt
```

and pass it as `--cacert`. If the cluster uses a custom default router
certificate, that CA is the wrong one: trust the CA that issued the
custom certificate instead.

In-cluster callers use their own pod's projected ServiceAccount token
(`/var/run/secrets/kubernetes.io/serviceaccount/token`) against the
Service `https://granite-3-2-2b-instruct-predictor.okd-openshift-ai-inference.svc:8443`,
trusting `service-ca.crt` from the same directory. Their ServiceAccount
needs the `get` Role binding above. Use a dedicated low-privilege
ServiceAccount for this, because the caller's token is sent on to the
predictor.

### opencode

`hack/opencode-ocp.sh` starts opencode against the granite instance.
Arguments pass through to opencode. It needs `opencode` on the PATH
and `oc` logged in to the cluster with rights to:

- get the Route `granite-3-2-2b-instruct` in
  `okd-openshift-ai-inference`;
- get `ingresses.config.openshift.io/cluster`;
- get the ConfigMap `default-ingress-cert` in
  `openshift-config-managed`;
- create a token for the `granite-3-2-2b-instruct-client`
  ServiceAccount (`serviceaccounts/token`).

A missing right stops the script with a Forbidden error before
opencode starts. The script:

- reads the apps domain from `ingresses.config/cluster` and the Route
  host, and stops when the host is not under that domain, before it
  creates a token;
- sets `OCP_INFERENCE_BASE_URL=https://<host>/v1`;
- writes the ingress CA to a temporary file (mode 600, removed when
  opencode exits) and sets `NODE_EXTRA_CA_CERTS` to it; a
  `NODE_EXTRA_CA_CERTS` file that is already set is kept in the bundle;
- creates a token for the client ServiceAccount, valid for 8h
  (`OCP_INFERENCE_TOKEN_DURATION` changes it), and passes it to opencode
  as `OCP_INFERENCE_TOKEN`;
- sets `OPENCODE_CONFIG` to `hack/opencode/opencode.jsonc`, which
  opencode merges with the user's own configuration.

The script runs `opencode --standalone`: a private server for that run
instead of opencode's shared background server. The token, the CA and
the repo configuration reach only that server and end with the run.

The script never prints the token or writes it to disk. opencode and
every process it starts (shell commands, MCP servers, plugins) inherit
`OCP_INFERENCE_TOKEN` in their environment. The token is limited to
`get` on the one InferenceService and expires after
`OCP_INFERENCE_TOKEN_DURATION`.

The config declares the `ocp` provider with the granite model, tool
calling on and a context of 20480 tokens, larger than the CPU
instance's `maxModelLen`. It holds no host, token or CA. It sets
opencode to ask before shell commands, file edits and web fetches,
because the model's tool calls run with the user's `oc` login and
files; reads are allowed.
The caveat above about a custom default router certificate applies to
the CA. The model runs on CPU, so answers are slow.

The CPU granite instance (`maxModelLen` 4096, about 10 tokens/s
prefill) cannot serve opencode's prompt: vLLM rejects a request over
4096 tokens with HTTP 400, and a shorter one exceeds the router
timeout above about 2700 tokens.

Two things widen what opencode trusts:

- The ingress CA is added to opencode's trust for all its TLS
  connections, not only those to the Route.
- A project `opencode.json` or `opencode.jsonc` or an `.opencode/`
  directory in the working directory merges over the repo config and
  can change the provider's `baseURL`, which sends the token there.
  Start opencode from a checkout you trust.

## Operations notes

- Recreate downtime: a change to the InferenceService stops the old pod
  before the new one starts, and the model load takes minutes.
- The first start pulls the runtime and the modelcar image, which are
  several GiB.
- The cluster needs a pull secret for registry.redhat.io.
