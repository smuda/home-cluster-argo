#!/usr/bin/env bash
# Tests hack/opencode-ocp.sh with stub oc and opencode binaries on PATH.
# No cluster, no network. Prints one line per check and exits non-zero
# when any check fails.
set -euo pipefail

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
SH=${SCRIPT_DIR}/opencode-ocp.sh
CONFIG=${SCRIPT_DIR}/opencode/opencode.jsonc

T=$(mktemp -d "${TMPDIR:-/tmp}/opencode-ocp-test.XXXXXX")
trap 'rm -rf "${T}"' EXIT

FAILS=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1${2:+ -- $2}"; FAILS=$((FAILS + 1)); }
# check <label> <test command...>: passes when the command succeeds.
check() {
  local label=$1
  shift
  if "$@"; then pass "${label}"; else fail "${label}"; fi
}
expect() { # expect <label> <actual> <expected>
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$3' got '$2'"; fi
}
has() { # has <label> <file> <fixed string>
  if grep -Fq -- "$3" "$2" 2> /dev/null; then pass "$1"; else fail "$1" "missing '$3'"; fi
}
hasre() { # hasre <label> <file> <extended regex>
  if grep -Eq -- "$3" "$2" 2> /dev/null; then pass "$1"; else fail "$1" "no match for /$3/"; fi
}
lacks() { # lacks <label> <file> <fixed string>
  if grep -Fq -- "$3" "$2" 2> /dev/null; then fail "$1" "found '$3'"; else pass "$1"; fi
}

# ------------------------------------------------------------------ static
check "opencode-ocp.sh is executable" test -x "${SH}"
check "opencode.jsonc exists" test -f "${CONFIG}"
has "opencode-ocp.sh: set -euo pipefail" "${SH}" 'set -euo pipefail'
if grep -Eq '(^|[[:space:]])(-k|-sk|-ks|--insecure|--insecure-skip-tls-verify)([[:space:]=]|$)|NODE_TLS_REJECT_UNAUTHORIZED' "${SH}"; then
  fail "opencode-ocp.sh: no insecure TLS flag"
else
  pass "opencode-ocp.sh: no insecure TLS flag"
fi

# ------------------------------------------------------------------ stubs
B=${T}/stubbin
mkdir -p "${B}"
# The stubs are written with printf so the test needs no here-document
# temp file. The variables are meant to expand when the stub runs, not
# here, so the single quotes are intended.
# shellcheck disable=SC2016
printf '%s\n' \
  '#!/bin/sh' \
  'echo "$*" >> "$STUB_LOG/oc.calls"' \
  'case "$*" in' \
  '  *whoami*) [ -n "${STUB_LOGGED_OUT:-}" ] && { echo "error: not logged in" >&2; exit 1; }; echo stub-user ;;' \
  '  *"get ingresses.config/cluster"*) printf "%s" "${STUB_DOMAIN-example.test}" ;;' \
  '  *"get route"*) printf "%s" "${STUB_HOST:-}" ;;' \
  '  *"create token"*) printf "%s\n" "${STUB_TOKEN:-}" ;;' \
  '  *"get configmap"*) printf "%s" "${STUB_CA:-}" ;;' \
  '  *) ;;' \
  'esac' \
  'exit 0' > "${B}/oc"
# shellcheck disable=SC2016
printf '%s\n' \
  '#!/bin/sh' \
  '{' \
  '  printf "ARGC=%s\n" "$#"' \
  '  for a in "$@"; do printf "ARG=%s\n" "$a"; done' \
  '  printf "OPENCODE_CONFIG=%s\n" "$OPENCODE_CONFIG"' \
  '  printf "OCP_INFERENCE_BASE_URL=%s\n" "$OCP_INFERENCE_BASE_URL"' \
  '  printf "NODE_EXTRA_CA_CERTS=%s\n" "$NODE_EXTRA_CA_CERTS"' \
  '  printf "OCP_INFERENCE_TOKEN=%s\n" "$OCP_INFERENCE_TOKEN"' \
  '  printf "PERM=%s\n" "$(stat -c %a "$NODE_EXTRA_CA_CERTS" 2> /dev/null || stat -f %Lp "$NODE_EXTRA_CA_CERTS")"' \
  '} > "$STUB_LOG/opencode.env"' \
  'cat "$NODE_EXTRA_CA_CERTS" > "$STUB_LOG/ca.copy" 2> /dev/null' \
  'exit "${STUB_OPENCODE_EXIT:-0}"' > "${B}/opencode"
chmod +x "${B}/oc" "${B}/opencode"

# A PATH with the system tools the script needs but no oc or opencode, so
# the missing-command cases do not depend on what is installed.
SYSBIN=${T}/sysbin
mkdir -p "${SYSBIN}"
for tool in dirname mktemp chmod rm cat stat; do
  ln -s "$(command -v "${tool}")" "${SYSBIN}/${tool}"
done

TOKEN=tok-UNIQUE-7f3a9c1d-DONOTLEAK
CAPEM='-----BEGIN CERTIFICATE-----
CLUSTERCAMARKER
-----END CERTIFICATE-----'

# run <name> [VAR=value...] [-- script args...]: runs the script with a
# fresh TMPDIR and the stubs first on PATH; the VAR=value pairs form its
# environment. The environment is built from scratch (env -i), so the
# caller's variables (NODE_EXTRA_CA_CERTS, OCP_INFERENCE_TOKEN_DURATION)
# and exported shell functions cannot change the outcome. Output lands
# in $T/run-<name>.
run() {
  local n=$1
  shift
  local d=${T}/run-${n}
  local -a envs=("HOME=${d}/home" "STUB_LOG=${d}/log" "TMPDIR=${d}/tmp")
  local -a path=("PATH=${B}:${PATH}")
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    case "$1" in
      PATH=*) path=("$1") ;;
      *) envs+=("$1") ;;
    esac
    shift
  done
  [ $# -eq 0 ] || shift
  mkdir -p "${d}/home" "${d}/log" "${d}/tmp"
  local rc=0
  env -i "${envs[@]}" "${path[@]}" "${BASH}" "${SH}" "$@" > "${d}/out" 2> "${d}/err" < /dev/null || rc=$?
  echo "${rc}" > "${d}/rc"
}
envv() { sed -n "s/^$2=//p" "${T}/run-$1/log/opencode.env" | head -1; }
leftover() { find "${T}/run-$1/tmp" -mindepth 1 | wc -l | tr -d ' '; }

# --------------------------------------------------------------- success
run ok STUB_DOMAIN=apps.example.test STUB_HOST=granite.apps.example.test \
  STUB_TOKEN="${TOKEN}" STUB_CA="${CAPEM}" -- --model x "a b" --flag=1
D=${T}/run-ok
expect "ok: exit status 0" "$(cat "${D}/rc")" 0
expect "ok: --standalone first, caller args unchanged and in order" \
  "$(grep '^ARG=' "${D}/log/opencode.env" | tr '\n' '|')" 'ARG=--standalone|ARG=--model|ARG=x|ARG=a b|ARG=--flag=1|'
expect "ok: OPENCODE_CONFIG is the repo's opencode.jsonc" "$(envv ok OPENCODE_CONFIG)" "${CONFIG}"
expect "ok: OCP_INFERENCE_BASE_URL" "$(envv ok OCP_INFERENCE_BASE_URL)" "https://granite.apps.example.test/v1"
expect "ok: OCP_INFERENCE_TOKEN reaches opencode" "$(envv ok OCP_INFERENCE_TOKEN)" "${TOKEN}"
CAF=$(envv ok NODE_EXTRA_CA_CERTS)
case "${CAF}" in
  "${D}/tmp"/*) pass "ok: CA file lives under TMPDIR" ;;
  *) fail "ok: CA file lives under TMPDIR" "${CAF}" ;;
esac
expect "ok: CA file mode" "$(envv ok PERM)" 600
has "ok: CA file holds the ingress CA" "${D}/log/ca.copy" CLUSTERCAMARKER
if [ -e "${CAF}" ]; then fail "ok: CA file removed afterwards" "${CAF}"; else pass "ok: CA file removed afterwards"; fi
expect "ok: nothing left in TMPDIR" "$(leftover ok)" 0
if grep -rFq "${TOKEN}" "${D}/out" "${D}/err" "${D}/log/oc.calls" "${D}/tmp"; then
  fail "ok: token not on stdout, stderr, in oc args or in TMPDIR"
else
  pass "ok: token not on stdout, stderr, in oc args or in TMPDIR"
fi
hasre "ok: route lookup by instance and namespace" "${D}/log/oc.calls" \
  'get route granite-3-2-2b-instruct -n okd-openshift-ai-inference .*\{\.spec\.host\}'
hasre "ok: token for the client ServiceAccount, 8h by default" "${D}/log/oc.calls" \
  'create token granite-3-2-2b-instruct-client -n okd-openshift-ai-inference --duration=8h'
hasre "ok: CA bundle from default-ingress-cert in openshift-config-managed" "${D}/log/oc.calls" \
  'openshift-config-managed.*configmap default-ingress-cert|configmap default-ingress-cert.*openshift-config-managed'
hasre "ok: apps domain from ingresses.config/cluster" "${D}/log/oc.calls" \
  'get ingresses\.config/cluster .*\{\.spec\.domain\}'
lacks "ok: no insecure flag to oc" "${D}/log/oc.calls" insecure
DL=$(grep -n 'ingresses.config/cluster' "${D}/log/oc.calls" | head -1 | cut -d: -f1 || true)
TL=$(grep -n 'create token' "${D}/log/oc.calls" | head -1 | cut -d: -f1 || true)
if [ -n "${DL}" ] && [ -n "${TL}" ] && [ "${DL}" -lt "${TL}" ]; then
  pass "ok: domain checked before the token is minted"
else
  fail "ok: domain checked before the token is minted" "domain line ${DL} token line ${TL}"
fi

run duration STUB_HOST=h.example.test STUB_TOKEN="${TOKEN}" STUB_CA="${CAPEM}" OCP_INFERENCE_TOKEN_DURATION=1h
hasre "OCP_INFERENCE_TOKEN_DURATION is honoured" "${T}/run-duration/log/oc.calls" 'create token .*--duration=1h'

run noargs STUB_HOST=h.example.test STUB_TOKEN="${TOKEN}" STUB_CA="${CAPEM}"
expect "no caller args: opencode gets exactly --standalone" \
  "$(grep '^ARG=' "${T}/run-noargs/log/opencode.env" | tr '\n' '|')" 'ARG=--standalone|'

# ------------------------------------------------------------- CA handling
printf 'EXISTINGCAMARKER\n' > "${T}/existing-ca.pem"
run keep STUB_HOST=h.example.test STUB_TOKEN="${TOKEN}" STUB_CA="${CAPEM}" NODE_EXTRA_CA_CERTS="${T}/existing-ca.pem"
D=${T}/run-keep
expect "keep: exit status 0" "$(cat "${D}/rc")" 0
E=$(grep -n EXISTINGCAMARKER "${D}/log/ca.copy" | cut -d: -f1 || true)
C=$(grep -n CLUSTERCAMARKER "${D}/log/ca.copy" | cut -d: -f1 || true)
if [ -n "${E}" ] && [ -n "${C}" ] && [ "${E}" -lt "${C}" ]; then
  pass "keep: existing CA is prepended to the cluster CA"
else
  fail "keep: existing CA is prepended to the cluster CA" "existing line ${E} cluster line ${C}"
fi
if [ "$(envv keep NODE_EXTRA_CA_CERTS)" != "${T}/existing-ca.pem" ]; then
  pass "keep: opencode gets its own temp file, not the user's"
else
  fail "keep: opencode gets its own temp file, not the user's"
fi
expect "keep: the user's CA file is untouched" "$(cat "${T}/existing-ca.pem")" EXISTINGCAMARKER
expect "keep: nothing left in TMPDIR" "$(leftover keep)" 0

run unreadable STUB_HOST=h.example.test STUB_TOKEN="${TOKEN}" STUB_CA="${CAPEM}" NODE_EXTRA_CA_CERTS="${T}/does-not-exist.pem"
expect "unreadable NODE_EXTRA_CA_CERTS: ignored, exit status 0" "$(cat "${T}/run-unreadable/rc")" 0
has "unreadable NODE_EXTRA_CA_CERTS: cluster CA used" "${T}/run-unreadable/log/ca.copy" CLUSTERCAMARKER

# ------------------------------------------------------------ exit status
run exit7 STUB_HOST=h.example.test STUB_TOKEN="${TOKEN}" STUB_CA="${CAPEM}" STUB_OPENCODE_EXIT=7
expect "opencode exit status 7 propagates" "$(cat "${T}/run-exit7/rc")" 7
expect "temp CA removed after a non-zero exit" "$(leftover exit7)" 0

# --------------------------------------------------------------- failures
# failrun <name> <message regex>: the script stopped before opencode with a
# message on stderr, left nothing in TMPDIR and printed no token.
failrun() {
  local d=${T}/run-$1
  if [ "$(cat "${d}/rc")" != 0 ]; then pass "$1: exits non-zero"; else fail "$1: exits non-zero" "rc=0"; fi
  if [ -e "${d}/log/opencode.env" ]; then fail "$1: opencode not started"; else pass "$1: opencode not started"; fi
  if grep -Eiq -- "$2" "${d}/err"; then pass "$1: message mentions /$2/"; else fail "$1: message mentions /$2/" "$(head -c 300 "${d}/err")"; fi
  expect "$1: nothing left in TMPDIR" "$(leftover "$1")" 0
  if grep -rFq "${TOKEN}" "${d}/out" "${d}/err"; then fail "$1: token not printed"; else pass "$1: token not printed"; fi
}
run nohost STUB_HOST='' STUB_TOKEN="${TOKEN}" STUB_CA="${CAPEM}"
failrun nohost 'no host on route granite-3-2-2b-instruct in okd-openshift-ai-inference'
run noca STUB_HOST=h.example.test STUB_TOKEN="${TOKEN}" STUB_CA=''
failrun noca 'ingress CA bundle is empty'
run notoken STUB_HOST=h.example.test STUB_TOKEN='' STUB_CA="${CAPEM}"
failrun notoken 'oc returned an empty token'
run loggedout STUB_HOST=h.example.test STUB_TOKEN="${TOKEN}" STUB_CA="${CAPEM}" STUB_LOGGED_OUT=1
failrun loggedout 'oc is not logged in; run oc login'

# The route host must be a strict subdomain of the apps domain. The check
# runs before the token is minted and before the CA is fetched.
domfail() { # domfail <name> <domain> <host> <message regex>
  run "$1" STUB_DOMAIN="$2" STUB_HOST="$3" STUB_TOKEN="${TOKEN}" STUB_CA="${CAPEM}"
  failrun "$1" "$4"
  if grep -Eq 'create token|get configmap' "${T}/run-$1/log/oc.calls" 2> /dev/null; then
    fail "$1: no token minted, no CA fetched"
  else
    pass "$1: no token minted, no CA fetched"
  fi
}
domfail dom-outside apps.example.com granite.other.example.net 'route host .* is not under the apps domain'
domfail dom-equal apps.example.com apps.example.com 'route host .* is not under the apps domain'
domfail dom-suffix-lookalike apps.example.com evil-apps.example.com 'route host .* is not under the apps domain'
domfail dom-domain-in-prefix apps.example.com granite.apps.example.com.attacker.tld 'route host .* is not under the apps domain'
domfail dom-empty-domain "" granite.apps.example.com 'apps domain of the cluster is empty'
run dom-nested STUB_DOMAIN=apps.example.com STUB_HOST=a.b.apps.example.com STUB_TOKEN="${TOKEN}" STUB_CA="${CAPEM}"
expect "dom-nested: a nested subdomain is accepted" "$(cat "${T}/run-dom-nested/rc")" 0

NOOC=${T}/nooc
mkdir -p "${NOOC}"
cp "${B}/opencode" "${NOOC}/opencode"
run nooc "PATH=${NOOC}:${SYSBIN}"
failrun nooc '^oc not found on PATH'
NOOPENCODE=${T}/noopencode
mkdir -p "${NOOPENCODE}"
cp "${B}/oc" "${NOOPENCODE}/oc"
run noopencode "PATH=${NOOPENCODE}:${SYSBIN}" STUB_HOST=h.example.test STUB_TOKEN="${TOKEN}" STUB_CA="${CAPEM}"
failrun noopencode '^opencode not found on PATH'

# ------------------------------------------------------------------- cwd
mkdir -p "${T}/elsewhere"
cd "${T}/elsewhere"
run cwd STUB_HOST=h.example.test STUB_TOKEN="${TOKEN}" STUB_CA="${CAPEM}"
expect "OPENCODE_CONFIG does not depend on the working directory" "$(envv cwd OPENCODE_CONFIG)" "${CONFIG}"

if [ "${FAILS}" -ne 0 ]; then
  echo "${FAILS} check(s) failed" >&2
  exit 1
fi
echo "all checks passed"
