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
{{ required "image.repository is required" .Values.image.repository }}:{{ required "version is required" .Values.version }}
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

{{/* Combines files from several Secrets into one folder. Takes a list of entries. */}}
{{- define "web-service.secretVolume" -}}
- name: secrets
  projected:
    defaultMode: 0440
    sources:
      {{- range . }}
      - secret:
          name: {{ .secretName }}
          items:
            - key: {{ .key }}
              path: {{ .fileName }}
      {{- end }}
{{- end }}
