# First-install checklist

Verifies on the cluster what reading the sources could not. Run it
once after the first sync of OpenShift AI on OCP. Index and
platform: [../README.md](../README.md).

Who runs it: a human with `oc` access to the cluster and a laptop
outside the cluster (rows 6 and 17 need that vantage point).
The commands only read, with these exceptions: row 1 may trigger an
Argo CD sync, row 5 creates a short-lived test pod, rows 6 and 7
create short-lived tokens and send requests to the model, and rows 14
and 15 use `oc exec` (the `pods/exec` permission). Row 6 writes
the ingress CA to a `mktemp` file; row 7 reuses it and removes it.

## Rules

- Write each measured value back next to its estimate in the docs
  (for example the memory row in [inference.md](inference.md)), with
  a line "Measured on <date>".
- A failing row becomes a new issue, linked from #141. Do not paste
  tokens, pull secrets or other secrets into issues. When you quote
  output, also redact usernames, group names, IPs and node names.
- Namespace `okd-openshift-ai-inference`, InferenceService
  `granite-3-2-2b-instruct`, client ServiceAccount
  `granite-3-2-2b-instruct-client`. The predictor pods carry the label
  `serving.kserve.io/inferenceservice=granite-3-2-2b-instruct`.

## Summary

| #   | Check                                          | Expected                 |
| --- | ---------------------------------------------- | ------------------------ |
| 1   | Smoke Job passed on first sync                 | `OK` in reply            |
| 2   | Pull secret covers `registry.redhat.io/rhai/`  | no `ErrImagePull`        |
| 3   | First modelcar pull time (events)              | learned                  |
| 4   | `Recreate` + 15m `startupProbe`, first install | 0 restarts               |
| 5   | 8080 via `oc run --rm` in ns; pod Ready        | timeout; Ready           |
| 6   | Router trusts service CA (laptop, Route)       | 200, not 503             |
| 7   | No token / `default` SA / client token         | 401 / 403 / 200          |
| 8   | ISVC `get` in `view` / `edit` / `admin`        | learned                  |
| 9   | 3.5 docs "not protected" line vs code          | from row 7               |
| 10  | GPU `-config` health                           | Healthy, `NoGPUNodes`    |
| 11  | `-config`: DSC, DSCI, GatewayConfig            | each Healthy             |
| 12  | ISVC transient Degraded on create              | learned                  |
| 13  | worker2 NFD `cpu-cpuid.*` labels               | learned                  |
| 14  | `pip show vllm`; KV cache log line             | `4.00` GiB               |
| 15  | `memory.peak` after rows 6-7                   | under `15Gi`             |
| 16  | vLLM `Avg ... throughput` log line             | 9.1-10.8 / 3.1-3.3 tok/s |
| 17  | First Dependabot run on Red Hat registry       | no auth error            |

Row 15 expects under `15Gi`, the predictor memory limit.

## Rows

### 1. Smoke Job passed on first sync

The PostSync hook Job sends one chat request as the client
ServiceAccount. Expected: the reply contains `OK`.

The Job is deleted on success, so the log is only readable while the
sync runs. Start this watcher before the sync; it retries until the
Job pod exists and then follows the log. Errors are shown on each
try (expect "not found" until the Job starts), and it gives up after
5 minutes:

```shell
for i in $(seq 1 150); do
  oc -n okd-openshift-ai-inference logs -f job/granite-3-2-2b-instruct-smoke-check && break
  sleep 2
done
```

Or watch the hook in the Argo CD UI during the sync. A failed Job is
kept, so its log stays readable. The hook only runs during a sync,
and a commit that only changes the hook does not make the app
OutOfSync, so on a later run trigger a sync first (Argo CD UI or
`argocd app sync okd-openshift-ai-inference`). Afterwards:

```shell
oc -n openshift-gitops get application okd-openshift-ai-inference \
  -o jsonpath='{.status.operationState.phase} {.status.sync.status} {.status.health.status}{"\n"}'
```

The phase `Succeeded` proves the hook passed, but it does not show
`OK`; only the log does.

### 2. Pull secret covers registry.redhat.io/rhai/

The modelcar image is `registry.redhat.io/rhai/modelcar-...`. Expected:
no `ErrImagePull` or `ImagePullBackOff` on the predictor pod.

```shell
oc -n okd-openshift-ai-inference get events \
  | grep -E 'ErrImagePull|ImagePullBackOff|Failed to pull' \
  || echo "no pull errors"
oc -n okd-openshift-ai-inference get pod \
  -l serving.kserve.io/inferenceservice=granite-3-2-2b-instruct \
  -o jsonpath='{.items[0].status.initContainerStatuses[*].state}{"\n"}{.items[0].status.containerStatuses[*].state}{"\n"}'
```

### 3. First modelcar pull time

Expected: learned. Read the time from the kubelet's `Pulled` events
(the message says "in <duration>"). Read the one for the modelcar
image (`registry.redhat.io/rhai/modelcar-...`); the runtime image has
its own `Pulled` event. Events expire after about an hour, so run
this soon after the first start.

```shell
oc -n okd-openshift-ai-inference get events \
  --field-selector reason=Pulled \
  -o custom-columns=TIME:.lastTimestamp,OBJECT:.involvedObject.name,MESSAGE:.message
```

### 4. Recreate and the 15m startupProbe on first install

Expected: 0 restarts on every container across the first install.

```shell
oc -n okd-openshift-ai-inference get deploy granite-3-2-2b-instruct-predictor \
  -o jsonpath='{.spec.strategy.type}{"\n"}'
oc -n okd-openshift-ai-inference get pod \
  -l serving.kserve.io/inferenceservice=granite-3-2-2b-instruct \
  -o custom-columns=POD:.metadata.name,READY:.status.containerStatuses[*].ready,RESTARTS:.status.containerStatuses[*].restartCount
```

The strategy prints `Recreate`. A restart count above 0 on
`kserve-container` means the probe window (90 failures at 10s) was
too short or vLLM crashed: read `oc logs --previous`.

### 5. Port 8080 is not reachable from a pod in the model namespace

The NetworkPolicy allows 8443 from any source and 8080 only from the
monitoring namespaces. Expected, from a test pod in the model
namespace: a visible `curl: (28)` timeout message, and the predictor
pod stays Ready. No output, or any other result, means the check
failed; it does not mean the port is closed.

The monitoring namespaces are allowed on 8080 by design, so the check
is not run from them.

The namespace enforces restricted Pod Security, so the test pod needs
a restricted securityContext. The override is self-contained (command,
args, image and securityContext, with `--override-type=strategic`), so
it does not depend on how `oc run` merges. The UID is assigned by the
SCC (`runAsNonRoot` with the ubi9 image).

```shell
POD_IP=$(oc -n okd-openshift-ai-inference get pod \
  -l serving.kserve.io/inferenceservice=granite-3-2-2b-instruct \
  -o jsonpath='{.items[0].status.podIP}')
IMG=registry.access.redhat.com/ubi9/ubi:9.9
probe() {
  oc -n okd-openshift-ai-inference run bypass-test --rm -i --restart=Never \
    --image="$IMG" --override-type=strategic \
    --overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"bypass-test","image":"'"$IMG"'","command":["curl"],"args":["-sSk","-m","5","-o","/dev/null","-w","%{http_code}\n","'"$1"'"],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}'
}
probe "http://$POD_IP:8080/health"
```

Positive control, to show routing works so the timeout above is the
NetworkPolicy: the same pod style against the proxy port, with `-k`
(already in the args). Expected: `401` or `403`.

```shell
probe "https://$POD_IP:8443/"
```

Then check the predictor: all containers Ready (compare with the
`READY` column in row 4).

```shell
oc -n okd-openshift-ai-inference get pod \
  -l serving.kserve.io/inferenceservice=granite-3-2-2b-instruct
```

A reply from `/health` on 8080 means the bypass is open. If a run is
interrupted, remove the pod:

```shell
oc -n okd-openshift-ai-inference delete pod bypass-test --ignore-not-found
```

### 6. Router trusts the service CA

From the laptop, through the Route, with the ingress CA and a client
token. Expected: HTTP 200, not 503 (a 503 means the router does not
trust the predictor's service certificate). The snippets work in bash
and zsh. The token goes to curl on stdin as a config line, never on
its command line.

```shell
HOST=$(oc -n okd-openshift-ai-inference get route granite-3-2-2b-instruct \
  -o jsonpath='{.spec.host}')
INGRESS_CA=$(mktemp)
oc -n openshift-config-managed get configmap default-ingress-cert \
  -o jsonpath='{.data.ca-bundle\.crt}' > "$INGRESS_CA"
call() {
  local args
  args=(-sS --cacert "$INGRESS_CA" -o /dev/null -w '%{http_code}\n'
    -H 'Content-Type: application/json'
    -d '{"model":"granite-3-2-2b-instruct","prompt":"Hello","max_tokens":16}'
    "https://$HOST/v1/completions")
  if [ -n "$1" ]; then
    printf 'header = "Authorization: Bearer %s"\n' "$1" | curl -K - "${args[@]}"
  else
    curl "${args[@]}"
  fi
}
TOKEN=$(oc -n okd-openshift-ai-inference create token \
  granite-3-2-2b-instruct-client --duration=10m)
call "$TOKEN"
unset TOKEN
```

### 7. No token, default ServiceAccount, client ServiceAccount

Expected: 401, 403, 200 in that order. Tokens last 10 minutes and
must never be pasted into an issue. Run it after row 6 in the same
shell (it reuses `call`, `HOST` and `INGRESS_CA`).

```shell
call
TOKEN=$(oc -n okd-openshift-ai-inference create token default --duration=10m)
call "$TOKEN"
TOKEN=$(oc -n okd-openshift-ai-inference create token \
  granite-3-2-2b-instruct-client --duration=10m)
call "$TOKEN"
unset TOKEN
rm -f "$INGRESS_CA"
```

### 8. InferenceService get in view, edit and admin

Expected: learned. The aggregated roles decide who passes the proxy's
SubjectAccessReview. Read what each role grants, and who can `get`
today:

```shell
for r in view edit admin; do
  echo "== $r"
  oc get clusterrole $r -o jsonpath='{range .rules[?(@.apiGroups[0]=="serving.kserve.io")]}{.resources}{" "}{.verbs}{"\n"}{end}'
done
oc adm policy who-can get inferenceservices.serving.kserve.io \
  -n okd-openshift-ai-inference
```

Record whether `inferenceservices` carries `get` in each role. To
test a real user, ask a user who holds only that role in the
namespace to run row 7 with their own token.

### 9. The 3.5 docs "not protected" line against the code

Compare the line in the RHOAI 3.5 docs that says some endpoint is
"not protected" with what row 7 showed. Expected: the answer follows
from row 7. A 401 without a token and a 403 for `default` mean the
annotation `security.opendatahub.io/enable-auth: "true"` protects the
Route and the Service on 8443; write down any difference from the docs
wording. The code side (kube-rbac-proxy, the Role) is described in
[inference.md](inference.md). The protection as the cluster shows it:

```shell
oc -n okd-openshift-ai-inference get route granite-3-2-2b-instruct \
  -o jsonpath='{.spec.tls.termination}{"\n"}'
oc -n okd-openshift-ai-inference get svc \
  -l serving.kserve.io/inferenceservice=granite-3-2-2b-instruct \
  -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.ports[*].port}{"\n"}{end}'
```

Expected: `reencrypt` for the Route, and port 8443 on the predictor
Service. The repository does not contain the docs line, so the runner
pastes the RHOAI 3.5 docs "not protected" line into the note.

### 10. GPU config health

Expected: the Application is Healthy and the ClusterPolicy is `ready`
with reason `NoGPUNodes` when no node has an NVIDIA GPU. See
[gpu.md](gpu.md).

```shell
oc -n openshift-gitops get application \
  okd-openshift-ai-nvidia-gpu-operator-config \
  -o jsonpath='{.status.health.status} {.status.sync.status}{"\n"}'
oc get clusterpolicy gpu-cluster-policy \
  -o jsonpath='{.status.state}{"\n"}{.status.conditions[*].reason}{"\n"}'
```

### 11. DataScienceCluster, DSCInitialization, GatewayConfig

Expected: each reports Healthy (see
[health-checks.md](health-checks.md)).

```shell
oc -n openshift-gitops get application okd-openshift-ai-config \
  -o jsonpath='{.status.health.status} {.status.sync.status}{"\n"}'
oc get dsc default-dsc
oc get dsci default-dsci
oc get gatewayconfig default-gateway
```

DSC and GatewayConfig show `READY True`; DSCI shows phase `Ready`.

### 12. InferenceService transient Degraded on create

Expected: learned. On a fresh create the InferenceService may show
`Ready=False` for a while, and Argo CD may report the Application
Degraded or Progressing. Watch both from the start of a sync, one
command per terminal (each runs until interrupted):

```shell
oc -n okd-openshift-ai-inference get isvc granite-3-2-2b-instruct -w
oc -n openshift-gitops get application okd-openshift-ai-inference -w \
  -o custom-columns=NAME:.metadata.name,HEALTH:.status.health.status,SYNC:.status.sync.status
```

Record whether Degraded appeared, for how long, and that it ended in
Healthy without a manual step. The conditions at any time:

```shell
oc -n okd-openshift-ai-inference get isvc granite-3-2-2b-instruct \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}{"\n"}{end}'
```

### 13. NFD cpu-cpuid labels on worker2

Expected: learned. The labels show which CPU features (for example
AVX512 and AMX) vLLM's CPU build can use on worker2. See
[node-feature-discovery.md](node-feature-discovery.md).

```shell
oc get node worker2.okd4.example.com --show-labels | tr ',' '\n' | grep cpu-cpuid
```

### 14. vLLM version and KV cache size

Expected: the KV cache line reports `4.00` GiB (from
`VLLM_CPU_KVCACHE_SPACE=4`). The version tells which vLLM the `3.5`
runtime tag resolves to. If `pip` is not on PATH, use Python:

```shell
oc -n okd-openshift-ai-inference exec deploy/granite-3-2-2b-instruct-predictor \
  -c kserve-container -- python3 -c 'import vllm; print(vllm.__version__)'
```

The version and the KV cache line:

```shell
oc -n okd-openshift-ai-inference exec deploy/granite-3-2-2b-instruct-predictor \
  -c kserve-container -- pip show vllm
oc -n okd-openshift-ai-inference logs deploy/granite-3-2-2b-instruct-predictor \
  -c kserve-container | grep -i 'kv cache'
```

### 15. Peak memory after rows 6 and 7

Expected: under `15Gi` (15360Mi). Run it after rows 6 and 7 so it
includes real requests. The cgroup value is in bytes.

```shell
oc -n okd-openshift-ai-inference exec deploy/granite-3-2-2b-instruct-predictor \
  -c kserve-container -- sh -c 'cat /sys/fs/cgroup/memory.peak 2>/dev/null || cat /sys/fs/cgroup/memory/memory.max_usage_in_bytes'
```

The second file is the cgroup v1 (older kernel) fallback. Divide by
1048576 for Mi. The peak includes page cache, so it can read higher
than the process's own use. Also check the pod was not OOMKilled (the
reason `OOMKilled` under `lastState.terminated`):

```shell
oc -n okd-openshift-ai-inference get pod \
  -l serving.kserve.io/inferenceservice=granite-3-2-2b-instruct \
  -o jsonpath='{.items[0].status.containerStatuses[*].lastState.terminated.reason}{"\n"}'
```

### 16. vLLM throughput log line

Measured on 2026-12-04 with 4 CPUs: prefill 9.1 to 10.8 tokens/s and
decode 3.1 to 3.3 tokens/s, for prompts of 1011 and 4146 tokens. The
table is in the Measured performance section of
[inference.md](inference.md). vLLM logs `Avg prompt throughput` and
`Avg generation throughput` about every 10 seconds while it handles
requests. Send requests (row 7) and read the line.

```shell
oc -n okd-openshift-ai-inference logs deploy/granite-3-2-2b-instruct-predictor \
  -c kserve-container | grep 'Avg' | tail -5
```

Record tokens per second against the 4 CPU limit.

### 17. First Dependabot run on the Red Hat registry

The `okd/openshift-ai-inference` helm entry in
`.github/dependabot.yml` is monthly. Expected: no authentication
error. An auth error is the failure signal.

Dependabot can parse only the repository/tag map in the values
(`smokeCheck.image`, `registry.access.redhat.com/ubi9/ubi`). The
runtimes' single-string `registry.redhat.io` images may not be parsed,
and `dependabot.yml` has no registries block. So the run is expected
to contact `registry.access.redhat.com`; a contact with
`registry.redhat.io` would be a surprise worth noting. Run this from
the repository directory:

```shell
RUN_ID=$(gh run list --workflow "Dependabot Updates" --limit 50 --json databaseId,displayTitle -q '[.[] | select(.displayTitle | contains("/okd/openshift-ai-inference"))][0].databaseId // empty')
if [ -n "$RUN_ID" ]; then
  gh run view "$RUN_ID" --log | grep -i -E 'registry\.access\.redhat\.com|registry\.redhat\.io|unauthorized|401|403'
else
  echo "no Dependabot run for /okd/openshift-ai-inference yet"
fi
```

The run titles carry the ecosystem and directory, for example "helm in
/okd/openshift-ai-inference - Update #...", so the first command picks
the newest run for that directory. The list may include other
directories. If RUN_ID is empty, no run for that directory exists yet
(list runs with `gh run list --workflow "Dependabot Updates" --limit
20` and check the titles).

Or in GitHub: Insights, Dependency graph, Dependabot, and open the
log of the run for `/okd/openshift-ai-inference`.

## Open unknowns

| Unknown                                     | Where it is answered                     |
| ------------------------------------------- | ---------------------------------------- |
| Pull secret covers `rhai/`                  | Row 2                                    |
| First pull time                             | Row 3                                    |
| Predictor admitted under `restricted`       | Rows 1 and 4, and the events check below |
| Router trusts the service CA                | Row 6                                    |
| The 8080 bypass is closed                   | Row 5                                    |
| The image's vLLM version                    | Row 14                                   |
| No-cost Developer Subscription covers RHOAI | No row: see below                        |

Admission under `restricted`: the pod must start with no Pod Security
rejection.

```shell
oc -n okd-openshift-ai-inference get events \
  | grep -i -E 'forbidden|violates' || echo "no admission errors"
```

The Developer Subscription question has no row, because the cluster
cannot answer it. Read Red Hat's Developer Subscription terms (the
no-cost subscription's product list on developers.redhat.com) and
check whether OpenShift AI is included, or ask Red Hat.
