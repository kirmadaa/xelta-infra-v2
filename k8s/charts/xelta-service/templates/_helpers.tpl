{{- define "xs.name" -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "xs.labels" -}}
app.kubernetes.io/name: {{ include "xs.name" . }}
app.kubernetes.io/part-of: xelta
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end -}}

{{- define "xs.image" -}}
{{- $repo := required "image.repository is required" .Values.image.repository -}}
{{- $tag := required "image.tag is required" .Values.image.tag -}}
{{- if eq $tag "latest" -}}{{- fail "image.tag must be a unique, immutable tag, not latest" -}}{{- end -}}
{{- if .Values.image.registry -}}{{ .Values.image.registry }}/{{ $repo }}:{{ $tag }}{{- else -}}{{ $repo }}:{{ $tag }}{{- end -}}
{{- end -}}

{{- define "xs.envSecret" -}}
{{- if eq (toString .Values.envFromSecret) "" -}}{{ include "xs.name" . }}-env{{- else -}}{{ .Values.envFromSecret }}{{- end -}}
{{- end -}}

{{/* Container spec shared by the API and the workers. Call with (dict "root" $ "c" <overrides>) */}}
{{- define "xs.container" -}}
{{- $root := .root -}}
{{- $c := .c -}}
image: {{ include "xs.image" $root }}
imagePullPolicy: {{ $root.Values.image.pullPolicy }}
{{- with $c.command }}
command: {{ toJson . }}
{{- end }}
{{- with $c.args }}
args: {{ toJson . }}
{{- end }}
{{- $shared := $root.Values.sharedSecret }}
{{- $own := not (kindIs "invalid" $root.Values.envFromSecret) }}
{{- if or $shared $own }}
envFrom:
  {{- /* Later entries win: the app's own Secret (region-specific Valkey/payment keys) overrides the shared one. */}}
  {{- if $shared }}
  - secretRef:
      name: {{ $shared }}
      optional: true
  {{- end }}
  {{- if $own }}
  - secretRef:
      name: {{ include "xs.envSecret" $root }}
  {{- end }}
{{- end }}
env:
  - name: SERVICE_NAME
    value: {{ include "xs.name" $root | quote }}
  {{- range $k, $v := (merge (dict) ($c.env | default dict) $root.Values.env) }}
  - name: {{ $k }}
    value: {{ $v | toString | quote }}
  {{- end }}
resources: {{ toJson $c.resources }}
securityContext: {{ toJson $root.Values.containerSecurityContext }}
{{- if $root.Values.secretFiles }}
volumeMounts:
  {{- range $i, $f := $root.Values.secretFiles }}
  - name: secret-file-{{ $i }}
    mountPath: {{ $f.mountPath }}
    readOnly: true
  {{- end }}
{{- end }}
{{- end -}}

{{- define "xs.podExtras" -}}
automountServiceAccountToken: false
terminationGracePeriodSeconds: {{ .Values.terminationGracePeriodSeconds }}
securityContext: {{ toJson .Values.podSecurityContext }}
{{- with .Values.nodeSelector }}
nodeSelector: {{ toJson . }}
{{- end }}
{{- with .Values.tolerations }}
tolerations: {{ toJson . }}
{{- end }}
{{- with .Values.affinity }}
affinity: {{ toJson . }}
{{- end }}
{{- if .Values.secretFiles }}
volumes:
  {{- range $i, $f := .Values.secretFiles }}
  - name: secret-file-{{ $i }}
    secret:
      secretName: {{ $f.secret }}
      optional: {{ $f.optional | default false }}
      items:
        - key: {{ $f.key }}
          path: {{ $f.key }}
  {{- end }}
{{- end }}
{{- end -}}

{{/* Probe handler: HTTP GET probes.path, or a TCP check when probes.type = tcp (no health route). */}}
{{- define "xs.probe" -}}
{{- if eq (.Values.probes.type | default "http") "tcp" -}}
tcpSocket: { port: http }
{{- else -}}
httpGet: { path: {{ .Values.probes.path }}, port: http }
{{- end -}}
{{- end -}}
