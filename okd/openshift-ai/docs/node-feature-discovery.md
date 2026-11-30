# Node Feature Discovery

Node Feature Discovery (NFD) labels nodes with their hardware
features. The NVIDIA GPU Operator selects GPU nodes by the NFD label
`feature.node.kubernetes.io/pci-10de.present=true`, so NFD must run
before the GPU Operator. It is enabled on OCP only
(`openshiftAiNodeFeatureDiscovery.use: true` in
`okd/_start/values-ocp.yaml`); OKD and hcp inherit `false`.

## Applications

| Application                                    | Wave | Chart                                          |
| ---------------------------------------------- | ---- | ---------------------------------------------- |
| okd-openshift-ai-node-feature-discovery        | 0    | okd/openshift-ai-node-feature-discovery        |
| okd-openshift-ai-node-feature-discovery-config | 10   | okd/openshift-ai-node-feature-discovery-config |

Both use project `openshift-ai` and namespace `openshift-nfd`. The
`-config` Application sets `CreateNamespace=false` (the operator
Application owns the namespace) and `config.use` (default true) turns
it off separately.

Flags in `okd/_start/values.yaml` (`openshiftAiNodeFeatureDiscovery`):

| Key              | Value               | What and why                                                                            |
| ---------------- | ------------------- | --------------------------------------------------------------------------------------- |
| use              | false (true on OCP) | Installs the operator. Off in base so only OCP gets it.                                 |
| namespace        | openshift-nfd       | The operator's suggested namespace (CSV annotation).                                    |
| podSecurityLevel | privileged          | nfd-worker uses hostPath volumes and hostNetwork, which restricted and baseline forbid. |
| config.use       | true                | Turns the -config Application off alone. Gated on use too.                              |

Accepted risk: the `okd` AppProject (any repo, every cluster-scoped
kind, destinations `okd-*` and `openshift-*`) can also deploy into
`openshift-nfd`, bypassing the allowlists of the `openshift-ai`
project. This is accepted because the `okd` project already allows
every cluster-scoped kind.

## Settings

- Subscription `nfd`, channel `stable`, source `redhat-operators`:
  the Red Hat NFD package (cluster-nfd-operator release-4.22).
  Source: <https://docs.okd.io/4.22/hardware_enablement/psap-node-feature-discovery-operator.html>
- `installPlanApproval: Automatic`: maintainer decision (auto
  updates). NVIDIA and Red Hat docs show Manual with a pinned CSV for
  other operators; no `startingCSV` is set so the channel head
  installs. Source: <https://docs.okd.io/4.22/hardware_enablement/psap-node-feature-discovery-operator.html>
- OperatorGroup targets its own namespace: the NFD CSV supports only
  OwnNamespace and SingleNamespace, so the AllNamespaces form used by
  keda would fail. Source: <https://github.com/openshift/cluster-nfd-operator/tree/release-4.22>
- Namespace labels (managedNamespaceMetadata, only when
  `argo.common.enableLabelManagement` is true; with it off none of
  these labels are set, the namespace is not privileged and the
  nfd-worker pods are rejected):
  - `pod-security.kubernetes.io/{enforce,audit,warn}: privileged`:
    nfd-worker mounts hostPath volumes and uses hostNetwork, both
    forbidden below privileged. The CR does not enable
    nfd-topology-updater, so it plays no part here. Source:
    <https://github.com/openshift/cluster-nfd-operator/blob/release-4.22/pkg/daemonset/daemonset.go>
  - `security.openshift.io/scc.podSecurityLabelSync: "false"`: OLM
    sets it "true" on openshift-nfd, and the label syncer would
    rewrite the levels above. Source:
    <https://docs.redhat.com/en/documentation/openshift_container_platform/4.22/html/authentication_and_authorization/understanding-and-managing-pod-security-admission>
  - `openshift.io/cluster-monitoring: "true"`: matches the CSV
    annotation `operatorframework.io/cluster-monitoring`. Source:
    <https://github.com/openshift/cluster-nfd-operator/tree/release-4.22>
- NodeFeatureDiscovery CR `nfd-instance` (the CSV alm-example):
  - no `operand.image`: the operator takes it from its own
    `NODE_FEATURE_DISCOVERY_IMAGE`.
  - `sleepInterval: 60s`, PCI classes 0200, 03 and 12 with the
    `vendor` label field: yields `pci-10de.present` for NVIDIA cards.
    Source: the CSV alm-example, <https://github.com/openshift/cluster-nfd-operator/tree/release-4.22>
- The CR renders only when the cluster serves
  `nfd.openshift.io/v1/NodeFeatureDiscovery`. A missing CRD gives an
  empty render, not a failed sync, so the retry does not fire for
  it; a later refresh brings the CR in. The `-config` Application
  keeps a retry (10 times, 30s doubling to 5m) for failures that do
  happen, e.g. the operator webhook not ready yet.

## Sources

- <https://github.com/openshift/cluster-nfd-operator/tree/release-4.22>
- <https://docs.okd.io/4.22/hardware_enablement/psap-node-feature-discovery-operator.html>
