#!/bin/bash
# Inputs from the environment: MODEL is the served model name, URL the
# full chat completions URL.
set -euo pipefail
: "${MODEL:?MODEL is not set}"
: "${URL:?URL is not set}"
SA=/var/run/secrets/kubernetes.io/serviceaccount
BODY='{"model":"'"$MODEL"'","messages":[{"role":"user","content":"Reply with the single word OK."}],"max_tokens":16,"temperature":0}'
rc=0
# The token goes in through a curl config on stdin, so it is
# never in any process argv (printf is a builtin).
TOKEN=$(cat "$SA/token")
CODE=$(printf 'header = "Authorization: Bearer %s"\n' "$TOKEN" | \
  curl -sS -K - --max-time 120 --cacert "$SA/service-ca.crt" \
  -H 'Content-Type: application/json' \
  -d "$BODY" -o /tmp/resp -w '%{http_code}' "$URL") || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "smoke check failed: curl exit code $rc"
  exit "$rc"
fi
python3 -I -c '
import json, re, sys
code, path = sys.argv[1:3]
body = open(path).read()
try:
    content = json.loads(body)["choices"][0]["message"]["content"]
except Exception:
    content = None
if code == "200" and isinstance(content, str) and re.search(r"\bok\b", content, re.I):
    print("smoke check passed: " + content)
    sys.exit(0)
print("smoke check failed: HTTP " + code)
print(body)
sys.exit(1)
' "$CODE" /tmp/resp
