{{- define "community-service.name" -}}{{ .Chart.Name }}{{- end }}
{{- define "community-service.fullname" -}}{{- if eq .Release.Name .Chart.Name -}}{{ .Chart.Name }}{{- else -}}{{ printf "%s-%s" .Release.Name .Chart.Name | trunc 63 | trimSuffix "-" }}{{- end -}}{{- end }}
