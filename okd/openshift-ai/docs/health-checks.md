# Argo CD health checks for the platform CRs

Argo CD has no built-in health for the OpenShift AI platform CRs, so a
broken platform would show no health at all. Three Lua checks
(DataScienceCluster, GatewayConfig and DSCInitialization) in
`spec.resourceHealthChecks` of the shared ArgoCD CR
(`okd/openshift-gitops/argocd-openshift-gitops.yaml`) fix that, so
`okd-openshift-ai-config` shows Degraded or Progressing instead. The
same list also holds the nvidia.com ClusterPolicy check, documented in
[gpu.md](gpu.md#health-check-nvidiacomclusterpolicy).

The checks are ungated: a kind that does not exist on a cluster type
is never evaluated, so they do nothing on OKD, hcp or kind. They have
no fixtures and no CI (decision in #128); try them by hand, see below.
There is deliberately no check for InferenceService (the built-in one
stays), ServingRuntime, OdhDashboardConfig, NodeFeatureDiscovery,
Auth or `argoproj.io/Application`.

The list is easy to extend: each check is one entry with `group`,
`kind` and `check`. Every check sets `hs.status` and `hs.message`; the
message is the condition reason and message where there is one. When
the `Ready` condition has neither, the message is `Ready` for a
healthy result and `Ready=<condition status>` otherwise (for example
`Ready=False`). `AdminAckRequired` alone is the message when the
condition has no message.

The DataScienceCluster and GatewayConfig Lua bodies are deliberate
copies. Edit them together and keep them identical apart from the
`AdminAckRequired` block.

Sources: the operator at
https://github.com/opendatahub-io/opendatahub-operator/tree/c8ffd8dc10249bafc61ec412d730c422ed9d1ae6
(rhoai-3.5). Status types in `api/common/types.go`; condition manager
in `pkg/controller/conditions/conditions.go` (`Ready` copies the first
unhappy dependent); `AdminAckRequired` is set in
`internal/controller/datasciencecluster/datasciencecluster_controller_actions.go`
(`checkUpgradeGates`); DSCI phases in
`api/dscinitialization/v2/dscinitialization_types.rhoai.go`.

## DataScienceCluster

Group `datasciencecluster.opendatahub.io`. Rows are evaluated top
down; the first match wins.

| Live status                                         | Health      |
| --------------------------------------------------- | ----------- |
| `ModulesReady` reason `AdminAckRequired`            | Suspended   |
| no status / conditions / `Ready`                    | Progressing |
| `Ready=True`, `observedGeneration` >= `generation`  | Healthy     |
| `Ready=True`, `observedGeneration` behind / missing | Progressing |
| `Ready=False`, `ProvisioningFailed`                 | Degraded    |
| `Ready=False` / `Unknown`, any other reason         | Progressing |

What and why:

- The `Ready` condition is the operator's aggregate. It copies the
  status and reason of the first unhappy dependent, and
  `ProvisioningFailed` is set on `ComponentsReady` and reaches `Ready`
  that way. So `Ready` alone is enough.
- `AdminAckRequired` means an upgrade waits for an admin to
  acknowledge it. That is a human gate, not a failure: Suspended.
- `observedGeneration` is read from `status.observedGeneration`, then
  from the `Ready` condition. A `Ready=True` the operator has not yet
  re-evaluated after a spec change would otherwise show Healthy for
  the old spec.
- Anything not clearly failed is Progressing, so a transient state does
  not page as Degraded.

## GatewayConfig

Group `services.platform.opendatahub.io`. Same as DataScienceCluster
without the `AdminAckRequired` row.

| Live status                                         | Health      |
| --------------------------------------------------- | ----------- |
| no status / conditions / `Ready`                    | Progressing |
| `Ready=True`, `observedGeneration` >= `generation`  | Healthy     |
| `Ready=True`, `observedGeneration` behind / missing | Progressing |
| `Ready=False`, `ProvisioningFailed`                 | Degraded    |
| `Ready=False` / `Unknown`, any other reason         | Progressing |

Source: `api/services/v1alpha1/gateway_types.go` (it embeds the common
status, so it has the same `Ready` condition).

## DSCInitialization

Group `dscinitialization.opendatahub.io`. By `status.phase`.

| `status.phase`            | Health      |
| ------------------------- | ----------- |
| `Ready`                   | Healthy     |
| `Error`                   | Degraded    |
| anything else, or missing | Progressing |

DSCI has no top-level `observedGeneration`, so it is judged on the
phase only. The message adds `status.errorMessage` when set.

## Trying a check by hand

No cluster is needed. Build a ConfigMap whose key is
`resource.customizations.health.<group>_<kind>` and whose value is the
`check:` Lua of the entry, then run the command on a sample object
carrying the status you want to test.

```yaml
# cm.yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: argocd-cm
  namespace: argocd
data:
  resource.customizations.health.dscinitialization.opendatahub.io_DSCInitialization: |
    <the check: Lua, indented four spaces>
```

```yaml
# obj.yaml
apiVersion: dscinitialization.opendatahub.io/v2
kind: DSCInitialization
metadata:
  name: default-dsci
  generation: 2
status:
  phase: Error
  errorMessage: example
```

```shell
argocd admin settings resource-overrides health obj.yaml \
  --argocd-cm-path cm.yaml 2>/dev/null
# STATUS: Degraded
# MESSAGE: phase: Error: example
```

Logs go to stderr, the result to stdout. For the generation rows set
`metadata.generation` and `status.observedGeneration` (or
`status.conditions[].observedGeneration` on `Ready`).
