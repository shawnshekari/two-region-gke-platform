{{/* One destination of a route. Takes: name, weight (optional) and multiCluster. */}}
{{- define "traffic.backend" -}}
- name: {{ .name }}
  port: 80
  {{- if .multiCluster }}
  # The pods of this slot in all clusters together.
  group: net.gke.io
  kind: ServiceImport
  {{- end }}
  {{- if hasKey . "weight" }}
  weight: {{ .weight }}
  {{- end }}
{{- end }}
