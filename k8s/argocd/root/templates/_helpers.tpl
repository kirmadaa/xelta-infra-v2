{{- define "root.check" -}}
{{- if not (has .Values.env (list "dev" "prep" "prod")) }}{{ fail "env must be dev, prep or prod" }}{{ end -}}
{{- if not (regexMatch "^[a-z]{2}-[a-z]+-[0-9]$" .Values.region) }}{{ fail "region is required" }}{{ end -}}
{{- if not (regexMatch "^[0-9]{12}$" (toString .Values.accountId)) }}{{ fail "accountId is required" }}{{ end -}}
{{- end -}}
