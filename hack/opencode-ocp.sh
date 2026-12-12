#!/usr/bin/env bash
# Starts opencode against the granite instance on OCP. See
# okd/openshift-ai/docs/inference.md, section "opencode". opencode runs
# with a private server (--standalone) so it gets this environment.
set -euo pipefail

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
NAMESPACE=okd-openshift-ai-inference
# Must match the model id in opencode/opencode.jsonc.
INSTANCE=granite-3-2-2b-instruct

for cmd in oc opencode; do
  command -v "${cmd}" > /dev/null || { echo "${cmd} not found on PATH" >&2; exit 1; }
done
oc whoami > /dev/null 2>&1 || { echo "oc is not logged in; run oc login" >&2; exit 1; }

HOST=$(oc get route "${INSTANCE}" -n "${NAMESPACE}" -o jsonpath='{.spec.host}')
[ -n "${HOST}" ] || { echo "no host on route ${INSTANCE} in ${NAMESPACE}" >&2; exit 1; }
DOMAIN=$(oc get ingresses.config/cluster -o jsonpath='{.spec.domain}')
[ -n "${DOMAIN}" ] || { echo "apps domain of the cluster is empty" >&2; exit 1; }
case "${HOST}" in
  ?*".${DOMAIN}") ;;
  *) echo "route host ${HOST} is not under the apps domain ${DOMAIN}" >&2; exit 1 ;;
esac

CA_FILE=$(mktemp "${TMPDIR:-/tmp}/opencode-ocp-ca.XXXXXX")
trap 'rm -f "${CA_FILE}"' EXIT
chmod 600 "${CA_FILE}"

INGRESS_CA=$(oc -n openshift-config-managed get configmap default-ingress-cert \
  -o jsonpath='{.data.ca-bundle\.crt}')
[ -n "${INGRESS_CA}" ] || { echo "ingress CA bundle is empty" >&2; exit 1; }
if [ -n "${NODE_EXTRA_CA_CERTS:-}" ] && [ -r "${NODE_EXTRA_CA_CERTS}" ]; then
  cat "${NODE_EXTRA_CA_CERTS}" > "${CA_FILE}"
  echo >> "${CA_FILE}"
fi
printf '%s\n' "${INGRESS_CA}" >> "${CA_FILE}"

OCP_INFERENCE_TOKEN=$(oc create token "${INSTANCE}-client" -n "${NAMESPACE}" \
  --duration="${OCP_INFERENCE_TOKEN_DURATION:-8h}")
[ -n "${OCP_INFERENCE_TOKEN}" ] || { echo "oc returned an empty token" >&2; exit 1; }

export OCP_INFERENCE_TOKEN
export OCP_INFERENCE_BASE_URL="https://${HOST}/v1"
export NODE_EXTRA_CA_CERTS="${CA_FILE}"
export OPENCODE_CONFIG="${SCRIPT_DIR}/opencode/opencode.jsonc"

status=0
opencode --standalone "$@" || status=$?
exit "${status}"
