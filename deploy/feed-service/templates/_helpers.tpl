{{- define "feed-service.name" -}}{{ .Chart.Name }}{{- end }}
{{- define "feed-service.fullname" -}}{{- if eq .Release.Name .Chart.Name -}}{{ .Chart.Name }}{{- else -}}{{ printf "%s-%s" .Release.Name .Chart.Name | trunc 63 | trimSuffix "-" }}{{- end -}}{{- end }}
