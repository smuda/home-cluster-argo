{{/*
The instances of a type as YAML (a null or missing map is empty; any
other non-map value fails the render).
Arguments: root (the top-level context), type (cpu or cuda).
Use: include ... | fromYaml
*/}}
{{- define "inference.instances" -}}
{{- $v := (index .root.Values .type).instances }}
{{- if and (not (kindIs "invalid" $v)) (not (kindIs "map" $v)) }}
{{- fail (printf "%s.instances must be a map; remove instances with null" .type) }}
{{- end }}
{{- toYaml (default dict $v) }}
{{- end }}

{{/*
The sorted names of all instances, cpu and cuda, as a YAML list.
Argument: root (the top-level context).
Use: include ... | fromYamlArray
*/}}
{{- define "inference.instanceNames" -}}
{{- $names := list }}
{{- range $type := list "cpu" "cuda" }}
{{- range $key := keys (include "inference.instances" (dict "root" $.root "type" $type) | fromYaml) }}
{{- $names = append $names $key }}
{{- end }}
{{- end }}
{{- toYaml (sortAlpha $names) }}
{{- end }}

{{/*
The effective settings of one instance as YAML: the type's defaults
merged with the instance, the instance winning. Maps merge deeply,
lists replace, and an empty value in the instance does not override a
non-empty default.
Arguments: root, type, key (the instance name).
*/}}
{{- define "inference.settings" -}}
{{- $defaults := (index .root.Values .type).defaults }}
{{- $inst := get (include "inference.instances" . | fromYaml) .key }}
{{- toYaml (mustMergeOverwrite (deepCopy $defaults) (deepCopy $inst)) }}
{{- end }}

{{/*
The served model name: model.name, or the instance name. The defaults
cannot carry a model block (see inference.validate), so the instance
alone decides.
Arguments: root, type, key.
*/}}
{{- define "inference.servedName" -}}
{{- $inst := get (include "inference.instances" . | fromYaml) .key }}
{{- dig "model" "name" .key $inst }}
{{- end }}

{{/*
Fails the render on an invalid instance, naming the key path.
Helm renders the cpu/ and cuda/ templates before validate.yaml, so the
templates that read instance settings include inference.validate
first: a bad value then fails with the key-path message instead of a
template error.
*/}}
{{- define "inference.validate" -}}
{{- $root := . }}
{{- $count := 0 }}
{{- range $type := list "cpu" "cuda" }}
{{- $ctx := dict "root" $root "type" $type }}
{{- if hasKey (default dict (index $root.Values $type).defaults) "model" }}
{{- fail (printf "%s.defaults.model is not allowed; set model under an instance" $type) }}
{{- end }}
{{- range $key, $inst := (include "inference.instances" $ctx | fromYaml) }}
{{- $count = add1 $count }}
{{- include "inference.validateInstance" (dict "root" $root "type" $type "key" $key "inst" $inst) }}
{{- end }}
{{- end }}
{{- $alerts := default dict $root.Values.alerts }}
{{- if not (kindIs "map" $alerts) }}
{{- fail "alerts must be a map" }}
{{- end }}
{{- $kv := $alerts.kvCacheUsage }}
{{- if not (and (include "inference.isNumber" $kv) (gt (float64 $kv) 0.0) (le (float64 $kv) 1.0)) }}
{{- fail "alerts.kvCacheUsage must be a number greater than 0 and at most 1" }}
{{- end }}
{{- $ttft := $alerts.timeToFirstTokenSeconds }}
{{- if not (and (include "inference.isNumber" $ttft) (gt (float64 $ttft) 0.0)) }}
{{- fail "alerts.timeToFirstTokenSeconds must be a positive number" }}
{{- end }}
{{- if and $root.Values.smokeCheck.enabled $count (not ($root.Files.Get "scripts/smoke-check.sh")) }}
{{- fail "scripts/smoke-check.sh is missing or empty; smokeCheck needs it" }}
{{- end }}
{{- end }}

{{/*
Per-instance checks. Arguments: root, type, key, inst.
The name limit is 51 so that <name>-smoke-check stays within 63.
*/}}
{{- define "inference.validateInstance" -}}
{{- $path := printf "%s.instances.%s" .type .key }}
{{- if not (kindIs "map" .inst) }}
{{- fail (printf "%s must be a map of settings" $path) }}
{{- end }}
{{- if not (and (regexMatch "^[a-z]([-a-z0-9]*[a-z0-9])?$" .key) (le (len .key) 51)) }}
{{- fail (printf "%s: the instance name must be a DNS-1035 label of at most 51 characters" $path) }}
{{- end }}
{{- $other := "cpu" }}
{{- if eq .type "cpu" }}
{{- $other = "cuda" }}
{{- end }}
{{- if hasKey (include "inference.instances" (dict "root" .root "type" $other) | fromYaml) .key }}
{{- fail (printf "%s: the instance name is also used in %s.instances; names must be unique across types" $path $other) }}
{{- end }}
{{- $uri := toString (dig "model" "storageUri" "" .inst) }}
{{- if not $uri }}
{{- fail (printf "%s.model.storageUri is required" $path) }}
{{- end }}
{{- if not (regexMatch `^oci://[^\s#@{}"]+@sha256:[a-f0-9]{64}$` $uri) }}
{{- fail (printf "%s.model.storageUri must be an oci:// URI pinned by digest (@sha256: and 64 hex digits)" $path) }}
{{- end }}
{{- if eq .type "cpu" }}
{{- $s := include "inference.settings" . | fromYaml }}
{{- if not (include "inference.positiveInt" $s.maxModelLen) }}
{{- fail (printf "%s.maxModelLen must be a positive integer" $path) }}
{{- end }}
{{- if not (include "inference.positiveInt" $s.kvCacheSpace) }}
{{- fail (printf "%s.kvCacheSpace must be a positive integer" $path) }}
{{- end }}
{{- if not (has (toString $s.dtype) (list "auto" "half" "float16" "bfloat16" "float" "float32")) }}
{{- fail (printf "%s.dtype must be one of auto, half, float16, bfloat16, float, float32" $path) }}
{{- end }}
{{- end }}
{{- $mns := (include "inference.settings" . | fromYaml).maxNumSeqs }}
{{- if not (kindIs "invalid" $mns) }}
{{- if not (include "inference.positiveInt" $mns) }}
{{- fail (printf "%s.maxNumSeqs must be a positive integer" $path) }}
{{- end }}
{{- end }}
{{- $tcp := (include "inference.settings" . | fromYaml).toolCallParser }}
{{- if not (kindIs "invalid" $tcp) }}
{{- if not (and (kindIs "string" $tcp) (or (not $tcp) (regexMatch "^[a-z0-9_-]+$" $tcp))) }}
{{- fail (printf "%s.toolCallParser must match ^[a-z0-9_-]+$" $path) }}
{{- end }}
{{- end }}
{{- $served := toString (include "inference.servedName" .) }}
{{- if not (regexMatch `^[A-Za-z0-9][A-Za-z0-9._/:-]*$` $served) }}
{{- fail (printf "%s.model.name must match ^[A-Za-z0-9][A-Za-z0-9._/:-]*$" $path) }}
{{- end }}
{{- end }}

{{/*
Prints true when the argument is a YAML number (float64, int or
int64), and nothing otherwise.
*/}}
{{- define "inference.isNumber" -}}
{{- if or (kindIs "float64" .) (kindIs "int" .) (kindIs "int64" .) }}true{{ end }}
{{- end }}

{{/*
Prints true when the argument is a positive whole number, and nothing
otherwise. A YAML number (float64, int or int64) must have a whole
value; a string must be digits only, with no sign or decimal point.
*/}}
{{- define "inference.positiveInt" -}}
{{- if kindIs "string" . }}
{{- if regexMatch "^[1-9][0-9]*$" . }}true{{ end }}
{{- else if or (kindIs "float64" .) (kindIs "int" .) (kindIs "int64" .) }}
{{- $n := int64 . }}
{{- if and (gt $n 0) (eq (float64 .) (float64 $n)) }}true{{ end }}
{{- end }}
{{- end }}
