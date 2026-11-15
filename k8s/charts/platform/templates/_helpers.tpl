{{/* Region short name, e.g. ap-south-1 -> aps1 */}}
{{- define "platform.short" -}}
{{- $m := dict "ap-south-1" "aps1" "eu-central-1" "euc1" "eu-west-3" "euw3" "us-east-1" "use1" "us-east-2" "use2" -}}
{{- required (printf "unknown region %q" .) (get $m .) -}}
{{- end -}}

{{/* server.<project>-<env>-<short>.k3s.internal for a region. Call with (dict "root" $ "region" "<region>") */}}
{{- define "platform.serverHost" -}}
{{- $g := .root.Values.global -}}
server.{{ $g.project }}-{{ required "global.env is required (root app parameter)" $g.env }}-{{ include "platform.short" .region }}.k3s.internal
{{- end -}}

{{/* The global Valkey regions: valkey.global.regions, or just this region when global is off. */}}
{{- define "platform.valkeyRegions" -}}
{{- $v := .Values.valkey -}}
{{- if $v.global.enabled -}}{{ toJson $v.global.regions }}{{- else -}}{{ toJson (list .Values.global.region) }}{{- end -}}
{{- end -}}
