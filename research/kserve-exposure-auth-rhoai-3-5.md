# KServe endpoint exposure and auth in RHOAI 3.5

Research for issue #124. Question: in Red Hat OpenShift AI 3.5
(`rhods-operator`, channel `eus-3.5`, CSV 3.5.x) on OCP 4.22, how
does a Standard-mode (RawDeployment) KServe `InferenceService` get
exposed, how is token authentication turned on when the
DataScienceCluster has the dashboard `Removed`, what has to be
declared by hand for a client to call an authenticated endpoint, and
what does the client send?

Builds on `research/openshift-ai-2-25-vs-3-x.md` (branch
`research/openshift-ai-2-25-vs-3-x`), which established that 3.5
KServe is RawDeployment (Standard) only and needs no Serverless,
Service Mesh 2 or Authorino for a plain `InferenceService`.

Researched 2026-11-29. Sources are the midstream source code at the
3.5 release tag or branch heads, pinned to commit SHAs below.
docs.redhat.com returned HTTP 403 to automated fetches (both the HTML
and PDF of the 3.5 "Deploying models" guide), so claims that rest only
on a search-result summary of a docs.redhat.com page are marked
"(search summary)". Nothing here was tested on a cluster.

## Sources

- [KS] `red-hat-data-services/kserve`, branch `rhoai-3.5` at
  `6f0454e9697347729eff92b4ae5409ae24b9d012` (2026-11-26):
  <https://github.com/red-hat-data-services/kserve/tree/6f0454e9697347729eff92b4ae5409ae24b9d012>
- [OMC] `red-hat-data-services/odh-model-controller`, branch
  `rhoai-3.5` at `5477557ac64dc0bfd0c2ca833e5bd874978ff8a5`
  (2026-11-25):
  <https://github.com/red-hat-data-services/odh-model-controller/tree/5477557ac64dc0bfd0c2ca833e5bd874978ff8a5>
- [RHO] `red-hat-data-services/rhods-operator`, tag `rhoai-3.5.4`:
  <https://github.com/red-hat-data-services/rhods-operator/tree/rhoai-3.5.4>
- [DB] `red-hat-data-services/odh-dashboard`, branch `rhoai-3.5` at
  `f2f6befff7e281b25404cfe26ab18cbfa94e530a` (2026-11-27), read only
  to see what the dashboard creates on the user's behalf:
  <https://github.com/red-hat-data-services/odh-dashboard/tree/f2f6befff7e281b25404cfe26ab18cbfa94e530a>
- [KRP] kube-rbac-proxy README:
  <https://github.com/brancz/kube-rbac-proxy/blob/master/README.md>
- [D35] RHOAI 3.5 "Deploying models", chapter 2 (search summary):
  <https://docs.redhat.com/en/documentation/red_hat_openshift_ai_self-managed/3.5/html/deploying_models/deploying_models>
- [D34] RHOAI 3.4 "Making inference requests to deployed models"
  (search summary):
  <https://docs.redhat.com/en/documentation/red_hat_openshift_ai_self-managed/3.4/html/deploying_models/making_inference_requests_to_deployed_models>
- [DL35] RHOAI 3.5 "Deploy models using Distributed Inference with
  llm-d" (search summary):
  <https://docs.redhat.com/en/documentation/red_hat_openshift_ai_self-managed/3.5/pdf/deploy_models_using_distributed_inference_with_llm-d/Red_Hat_OpenShift_AI_Self-Managed-3.5-Deploy_models_using_Distributed_Inference_with_llm-d-en-US.pdf>

## Who does what

Two controllers handle a Standard `InferenceService` on OpenShift:

- The KServe controller (midstream fork) builds the predictor
  Deployment, Service, the auth sidecar and the status URL [KS].
- odh-model-controller builds the OpenShift Route and the
  auth-delegator ClusterRoleBinding. Its InferenceService reconciler
  says "Only RawDeployment mode is supported" and runs the same
  sub-reconcilers for every ISVC
  ([inferenceservice_controller.go](https://github.com/red-hat-data-services/odh-model-controller/blob/5477557ac64dc0bfd0c2ca833e5bd874978ff8a5/internal/controller/serving/inferenceservice_controller.go#L162),
  [kserve_raw_inferenceservice_reconciler.go](https://github.com/red-hat-data-services/odh-model-controller/blob/5477557ac64dc0bfd0c2ca833e5bd874978ff8a5/internal/controller/serving/reconcilers/kserve_raw_inferenceservice_reconciler.go)).
  Its watch has no namespace-label or dashboard filter (same file,
  `SetupWithManager`).

Both are deployed by the KServe module operator whenever
`kserve.managementState: Managed`. odh-model-controller is a fixed
component of the module with no `enabled` gate
([components.go](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/kserve-module/pkg/kservemodule/components.go#L50)).
Nothing in either code path reads the dashboard component's state.
The dashboard only writes the same labels, annotations and RBAC
objects described below [DB].

## Exposure

The answer is an OpenShift Route created by odh-model-controller,
opted into per ISVC by a label. Without that label the model is
cluster-local only.

- Opt-in label: `networking.kserve.io/visibility: exposed`. It is
  read from `metadata.labels`, not annotations. Any other value, or
  no label, logs "Skipping route creation" and creates no Route
  ([kserve_raw_route_reconciler.go](https://github.com/red-hat-data-services/odh-model-controller/blob/5477557ac64dc0bfd0c2ca833e5bd874978ff8a5/internal/controller/serving/reconcilers/kserve_raw_route_reconciler.go#L91-L102);
  constants `KserveNetworkVisibility` and
  `LabelEnableKserveRawRoute = "exposed"` in
  [constants.go](https://github.com/red-hat-data-services/odh-model-controller/blob/5477557ac64dc0bfd0c2ca833e5bd874978ff8a5/internal/controller/constants/constants.go#L31-L43)).
- The Route is named after the ISVC, lives in its namespace, is owned
  by it (deleted with it), and points at the transformer Service if
  there is one, else the predictor Service (same file).
- Route TLS depends on the auth annotation (same file,
  [L167-L178](https://github.com/red-hat-data-services/odh-model-controller/blob/5477557ac64dc0bfd0c2ca833e5bd874978ff8a5/internal/controller/serving/reconcilers/kserve_raw_route_reconciler.go#L167-L178)):
  - auth off: `edge` termination, target port `http`, so the router
    talks plain HTTP to the model container.
  - auth on: `reencrypt` termination, target port `https` (the auth
    proxy on 8443). Both redirect insecure traffic.
- Route timeout: the `haproxy.router.openshift.io/timeout` annotation
  is set to the sum of component timeouts unless the ISVC carries
  that annotation itself
  ([utils.go](https://github.com/red-hat-data-services/odh-model-controller/blob/5477557ac64dc0bfd0c2ca833e5bd874978ff8a5/internal/controller/utils/utils.go#L227)).
- Kubernetes Ingress: never created. The KServe module forces
  `ingress.disableIngressCreation: true` in `inferenceservice-config`
  on every reconcile
  ([configmap.go](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/kserve-module/pkg/kservemodule/configmap.go#L68-L77)).
  The upstream value `networking.kserve.io/visibility: cluster-local`
  only suppresses that Ingress
  ([kube_ingress_reconciler.go](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/pkg/controller/v1beta1/inferenceservice/reconcilers/ingress/kube_ingress_reconciler.go#L66-L75)),
  so on RHOAI it has no visible effect. Leaving the label off is
  what keeps a model internal.
- Gateway API: not used for `InferenceService`. The shipped config
  has `enableGatewayApi: false`
  ([inferenceservice-config-patch.yaml](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/config/overlays/odh/patches/inferenceservice-config-patch.yaml#L27-L43)).
  The `openshift-ai-inference` Gateway and Kuadrant/Authorino
  `AuthPolicy` objects in odh-model-controller belong to the
  `LLMInferenceService` (llm-d) path only (`serving/llm/` package in
  [OMC]).
- Status URL: with the label, `status.url` is the Route URL.
  Without it, it is the in-cluster Service host over `http`, or
  `https` on port 8443 when auth is on
  ([kube_ingress_reconciler.go](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/pkg/controller/v1beta1/inferenceservice/reconcilers/ingress/kube_ingress_reconciler.go#L134-L198)).
- Search summary only: the 3.5 "Deploying models" guide still
  carries the line "By default in KServe, models are exposed outside
  the cluster and not protected with authentication" [D35]. That
  does not match the Standard-mode code above, where no Route
  exists without the label. Unverified which is meant; the code is
  the stronger evidence.

### GatewayConfig is not the KServe exposure path

- The DSCI controller always creates a `GatewayConfig` named
  `default-gateway` if none exists ("always have one in the cluster
  but up to user to config")
  ([dscinitialization_controller.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/internal/controller/dscinitialization/dscinitialization_controller.go#L278-L282)).
- It drives the platform gateway `data-science-gateway` in
  `openshift-ingress`, with `kube-auth-proxy` doing OpenShift OAuth
  or OIDC, envoy filters, and dashboard redirects
  ([gateway_support.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/internal/controller/services/gateway/gateway_support.go#L36-L107),
  [gateway_controller.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/internal/controller/services/gateway/gateway_controller.go)).
  `ingressMode: OcpRoute` adds one reencrypt Route for that
  gateway's hostname
  ([ocp_routes.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/internal/controller/services/gateway/ocp_routes.go),
  [gateway-ocp-route.tmpl.yaml](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/internal/controller/services/gateway/resources/gateway-ocp-route.tmpl.yaml)).
- No code in the KServe module or the odh-model-controller
  `InferenceService` path references `GatewayConfig` or
  `data-science-gateway` (grep over [KS] `kserve-module/` and [OMC]
  `internal/`). Its settings do not change how an ISVC is exposed.
- GitOps note: when `ingressMode` is empty, the operator detects the
  mode and, if the gateway Service already exists, writes the field
  back with `Update`
  ([gateway_support.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/internal/controller/services/gateway/gateway_support.go#L670-L703)).
  If Argo CD owns `default-gateway`, set `ingressMode` explicitly to
  avoid drift. What the gateway does with the dashboard `Removed`
  was not researched.

## Authentication

Token auth is turned on per ISVC with the annotation
`security.opendatahub.io/enable-auth: "true"`. It is kube-rbac-proxy
doing a TokenReview and a SubjectAccessReview. No Authorino,
Service Mesh or dashboard is involved.

- The proxy sidecar is always injected. For a new ISVC Deployment
  the KServe controller adds a `kube-rbac-proxy` container whatever
  the annotation says, "to avoid pod-template rollouts when auth is
  later toggled"
  ([deployment_reconciler.go](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/pkg/controller/v1beta1/inferenceservice/reconcilers/deployment/deployment_reconciler.go#L155-L175)).
  It listens on 8443 (TLS from the OpenShift serving-cert secret
  `<component>-serving-cert`) and forwards to
  `http://localhost:<model port>`
  ([L496-L540](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/pkg/controller/v1beta1/inferenceservice/reconcilers/deployment/deployment_reconciler.go#L496-L540);
  `OauthProxyPort = 8443` in
  [constants_odh.go](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/pkg/constants/constants_odh.go)).
  The pod gets `automountServiceAccountToken: true` (L419).
- The annotation is the switch. With `"true"` (case-insensitive):
  - The predictor Service's port 80 is replaced by `https` on 8443
    targeting the proxy
    ([service_reconciler_odh.go](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/pkg/controller/v1beta1/inferenceservice/reconcilers/service/service_reconciler_odh.go#L59-L80)).
  - The Route switches to reencrypt on `https` (see Exposure).
  - odh-model-controller creates a ClusterRoleBinding
    `<namespace>-<sa>-auth-delegator` that binds the predictor's
    ServiceAccount (`default` unless
    `spec.predictor.serviceAccountName` is set) to
    `system:auth-delegator`, so the proxy may call TokenReview and
    SubjectAccessReview
    ([kserve_raw_clusterrolebinding_reconciler.go](https://github.com/red-hat-data-services/odh-model-controller/blob/5477557ac64dc0bfd0c2ca833e5bd874978ff8a5/internal/controller/serving/reconcilers/kserve_raw_clusterrolebinding_reconciler.go#L88-L110),
    [clusterrolebinding.go](https://github.com/red-hat-data-services/odh-model-controller/blob/5477557ac64dc0bfd0c2ca833e5bd874978ff8a5/internal/controller/resources/clusterrolebinding.go#L79-L140)).
    It is removed when no auth-enabled ISVC uses that SA any more.
  - Missing annotation, `"false"` or any non-boolean value means auth
    off: the Route goes edge to `http`, bypassing the proxy (route
    reconciler `strconv.ParseBool` fallback to false, L91-L94).
- What the proxy checks: an immutable ConfigMap
  `<isvc>-kube-rbac-proxy-sar-config`, owned by the ISVC, holds the
  SAR attributes. The caller must be allowed `get` on
  `inferenceservices.serving.kserve.io` named `<isvc>` in that
  namespace
  ([deployment_reconciler.go](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/pkg/controller/v1beta1/inferenceservice/reconcilers/deployment/deployment_reconciler.go#L608-L632)).
  kube-rbac-proxy validates a bearer token with a TokenReview, then
  runs that SubjectAccessReview [KRP].
- DSC `kserve.oauthProxy` does not turn auth on. It only overrides
  the sidecar's CPU and memory requests and limits in the
  `oauthProxy` key of `inferenceservice-config`
  ([kserve_types.go](https://github.com/red-hat-data-services/rhods-operator/blob/rhoai-3.5.4/api/components/v1alpha1/kserve_types.go#L43-L74),
  [configmap.go](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/kserve-module/pkg/kservemodule/configmap.go#L86-L103)).
  Omitted, the shipped defaults apply: 100m/64Mi requests, 200m/128Mi
  limits, image from the `kube-rbac-proxy` parameter
  ([inferenceservice-config-patch.yaml](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/config/overlays/odh/patches/inferenceservice-config-patch.yaml#L8-L15)).
  If that key were missing or unparsable, `getOauthProxyConfig`
  returns nil and container generation fails with "oauthProxy config
  is nil", so every new ISVC Deployment would fail, not only
  auth-enabled ones (L1102-L1114 and L506-L508 of
  `deployment_reconciler.go`). The module does not remove it, so
  this only bites if someone edits that ConfigMap.
- Other annotations seen in the code:
  - `security.opendatahub.io/auth-proxy-type: kube-rbac-proxy` forces
    migration of a legacy `oauth-proxy` sidecar on existing
    Deployments. New Deployments always get kube-rbac-proxy (same
    file, L180-L227).
  - `security.opendatahub.io/enable-auth` is in the shipped
    `serviceAnnotationDisallowedList`, but in Standard mode the code
    takes it out of that list, "so the deployment reconciler can
    read it directly from the component metadata"
    ([annotation_filter_odh.go](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/pkg/controller/v1beta1/inferenceservice/components/annotation_filter_odh.go#L27-L39)).
    Setting it on the ISVC `metadata.annotations` is enough.
- Contrast with llm-d: for `LLMInferenceService` the same annotation
  defaults to on (only `"false"` disables it) and is enforced by an
  Authorino `AuthPolicy` through Red Hat Connectivity Link
  ([authpolicy.go](https://github.com/red-hat-data-services/odh-model-controller/blob/5477557ac64dc0bfd0c2ca833e5bd874978ff8a5/internal/controller/resources/authpolicy.go#L86-L93);
  [DL35], search summary). For `InferenceService` it defaults to
  off.

### Possible bypass inside the cluster (inference, not tested)

With auth on, the model container still listens on its own port (for
example 8080) inside the pod; only the Service port is swapped to
8443. The DSC default `rawDeploymentServiceConfig: Headless` makes
the KServe module set `serviceClusterIPNone: true`
([configmap.go](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/kserve-module/pkg/kservemodule/configmap.go#L69-L83)),
so the predictor Service name resolves straight to pod IPs. An
in-cluster client that dials `<isvc>-predictor.<ns>.svc:8080` would
then reach the model without passing the proxy. The
odh-model-controller ISVC sub-reconciler list contains no
NetworkPolicy reconciler
([kserve_raw_inferenceservice_reconciler.go](https://github.com/red-hat-data-services/odh-model-controller/blob/5477557ac64dc0bfd0c2ca833e5bd874978ff8a5/internal/controller/serving/reconcilers/kserve_raw_inferenceservice_reconciler.go)).
A NetworkPolicy that only admits 8443 (plus the router and
monitoring) would close this. Not verified on a cluster.

## What to declare by hand (dashboard Removed)

The controllers create the Route, the auth-delegator CRB, the SAR
ConfigMap and the sidecar. The caller identity and its permission are
not created by anything except the dashboard. Without it, declare
them yourself. The dashboard's own pattern [DB]:

- ServiceAccount `<isvc>-sa`, Role `<isvc>-view-role`, RoleBinding
  `<isvc>-view`, and one or more Secrets named
  `<display-name>-<isvc>-sa`
  ([auth.ts](https://github.com/red-hat-data-services/odh-dashboard/blob/f2f6befff7e281b25404cfe26ab18cbfa94e530a/packages/model-serving/src/concepts/auth.ts)).
- Role rule: `get` on `serving.kserve.io` `inferenceservices` with
  `resourceNames: [<isvc>]`
  ([roles.ts](https://github.com/red-hat-data-services/odh-dashboard/blob/f2f6befff7e281b25404cfe26ab18cbfa94e530a/frontend/src/api/k8s/roles.ts)).
  This matches the SAR the proxy performs.
- Secret type `kubernetes.io/service-account-token` with annotation
  `kubernetes.io/service-account.name: <isvc>-sa`, so the token
  controller fills in a long-lived token
  ([secrets.ts](https://github.com/red-hat-data-services/odh-dashboard/blob/f2f6befff7e281b25404cfe26ab18cbfa94e530a/frontend/src/api/k8s/secrets.ts#L120-L137)).

The names are a dashboard convention, not something the controllers
look for. Any identity with that `get` permission passes. The
ServiceAccount does not need to be the predictor's pod SA. A
short-lived `oc create token <sa>` token should also pass the
TokenReview, and so should a human's OpenShift OAuth token, given
the RBAC. That follows from TokenReview semantics and was not tested.
The llm-d docs use the `oc create token` route for
`LLMInferenceService` ([DL35], search summary).

A GitOps sketch of the whole set (not tested):

```yaml
apiVersion: serving.kserve.io/v1beta1
kind: InferenceService
metadata:
  name: my-model
  namespace: models
  labels:
    networking.kserve.io/visibility: exposed  # omit = internal
  annotations:
    security.opendatahub.io/enable-auth: "true"
spec:
  predictor: {}  # model and runtime omitted
---
apiVersion: v1
kind: ServiceAccount
metadata: {name: my-model-client, namespace: models}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata: {name: my-model-view-role, namespace: models}
rules:
  - apiGroups: [serving.kserve.io]
    resources: [inferenceservices]
    resourceNames: [my-model]
    verbs: [get]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: my-model-view, namespace: models}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role,
          name: my-model-view-role}
subjects:
  - {kind: ServiceAccount, name: my-model-client, namespace: models}
---
apiVersion: v1
kind: Secret
metadata:
  name: my-model-client-token
  namespace: models
  annotations:
    kubernetes.io/service-account.name: my-model-client
type: kubernetes.io/service-account-token
```

The Secret holds a credential once the token controller fills it.
Declaring the empty shell in Git is fine. Argo CD will then show it
as drifted unless `data` is ignored, which was not checked.

## What the client sends

- Header `Authorization: Bearer <token>` [KRP]. The RHOAI 3.4 docs
  show the same form, `-H 'Authorization: Bearer <token>'`, for
  token-protected deployments ([D34], search summary).
- External: `https://<route host>/<runtime path>`. The Route serves
  on the router's HTTPS port (443) ([D34], search summary). The path
  depends on the runtime (for example the OpenAI-style API on vLLM),
  which is out of scope here.
- In cluster with auth on:
  `https://<isvc>-predictor.<ns>.svc.cluster.local:8443/...`, which
  is what `status.address.url` reports
  ([kube_ingress_reconciler.go](https://github.com/red-hat-data-services/kserve/blob/6f0454e9697347729eff92b4ae5409ae24b9d012/pkg/controller/v1beta1/inferenceservice/reconcilers/ingress/kube_ingress_reconciler.go#L147-L153)).
  The certificate comes from the OpenShift service CA (serving-cert
  annotation in `service_reconciler_odh.go`), so the client must
  trust the `openshift-service-ca.crt` bundle.
- Without auth, a token is not needed. Through the Route the URL is
  still `https` because of edge termination.
- Expected failures: a missing or invalid token should give 401 and
  a valid token without the `get` permission 403. These codes are
  the usual kube-rbac-proxy behaviour but are not stated in [KRP]
  and were not tested.

## Leaning (input for grilling, not a decision)

For a model that should be callable from outside the cluster in
GitOps, with the dashboard `Removed`:

- Put the `exposed` label and `enable-auth: "true"` on the ISVC.
- Declare a client ServiceAccount, a Role scoped by `resourceNames`
  and a RoleBinding in the model namespace.
- Hand the client a token. A Sealed Secret is not needed for the
  token itself. Either let the token controller fill a
  `service-account-token` Secret, or mint short-lived tokens with
  `oc create token`.
- Leave `GatewayConfig` alone for KServe purposes, but pin
  `ingressMode` if Argo CD manages it.
- Add a NetworkPolicy so in-cluster callers cannot skip the proxy
  on the model port. Verify the bypass on the cluster first.

Open points:

- Should the long-lived token Secret live in Git (empty shell, filled
  in cluster), or should clients use short-lived `oc create token`?
- Does the router trust the service CA for the reencrypt Route
  without `destinationCACertificate`? The Route template sets no
  CA and no `router.openshift.io/service-ca-certificate` annotation.
  Not verified.
- The 3.5 doc line "models are exposed outside the cluster and not
  protected" (search summary) versus the code. Check once the docs
  can be read.
