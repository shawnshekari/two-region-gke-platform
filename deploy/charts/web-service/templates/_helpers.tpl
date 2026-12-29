{{/* Names and labels used by every template. */}}
{{- define "web-service.name" -}}
{{- $name := required "applicationName is required" .Values.applicationName -}}
{{- $slot := required "releaseSlot is required" .Values.releaseSlot -}}
{{- if not (has $slot (list "blue" "green")) }}{{ fail "releaseSlot must be blue or green" }}{{ end -}}
{{- printf "%s-%s" $name $slot -}}
{{- end }}

{{- define "web-service.selectorLabels" -}}
app.kubernetes.io/name: {{ .Values.applicationName }}
release-slot: {{ .Values.releaseSlot }}
{{- end }}

{{- define "web-service.image" -}}
{{- $repository := required "image.repository is required" .Values.image.repository -}}
{{- $version := required "version is required" .Values.version -}}
{{- if .Values.image.digest -}}
{{- if not (regexMatch "^sha256:[0-9a-f]{64}$" .Values.image.digest) }}{{ fail "image.digest must look like sha256:..." }}{{ end -}}
{{ $repository }}@{{ .Values.image.digest }}
{{- else -}}
{{ $repository }}:{{ $version }}
{{- end -}}
{{- end }}

{{- define "web-service.identity" -}}
- name: APP_VERSION
  value: {{ .Values.version | quote }}
- name: CLUSTER_NAME
  value: {{ required "clusterName is required" .Values.clusterName | quote }}
- name: RELEASE_SLOT
  value: {{ .Values.releaseSlot | quote }}
{{- end }}

{{- define "web-service.containerSecurity" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: [ALL]
{{- end }}

{{- define "web-service.podSecurity" -}}
runAsNonRoot: true
runAsUser: 10001
runAsGroup: 10001
fsGroup: 10001
seccompProfile:
  type: RuntimeDefault
{{- end }}

{{/*
Puts secret files into one folder. Takes: files, the list of entries; name, the name of the
SecretProviderClass; and project, which is empty when the files are in Kubernetes Secrets.
*/}}
{{- define "web-service.secretVolume" -}}
- name: secrets
  {{- if .project }}
  csi:
    driver: secrets-store-gke.csi.k8s.io
    readOnly: true
    volumeAttributes:
      secretProviderClass: {{ .name }}
  {{- else }}
  projected:
    defaultMode: 0440
    sources:
      {{- range .files }}
      - secret:
          name: {{ .secretName }}
          items:
            - key: {{ .key }}
              path: {{ .fileName }}
      {{- end }}
  {{- end }}
{{- end }}

{{/* Lists the files that Secret Manager should deliver. Takes: files and project. */}}
{{- define "web-service.secretManagerFiles" -}}
{{- $project := .project -}}
{{- range .files }}
- resourceName: "projects/{{ $project }}/secrets/{{ required "secretManagerName is required" .secretManagerName }}/versions/latest"
  path: {{ .fileName | quote }}
{{- end }}
{{- end }}
