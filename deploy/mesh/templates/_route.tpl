{{- define "mesh.route" -}}
- name: {{ .r.name }}
  match:
    - uri:
        {{- toYaml .r.uri | nindent 8 }}
      {{- if .r.methods }}
      method:
        regex: {{ join "|" .r.methods | quote }}
      {{- end }}
  route:
    - destination:
        host: {{ printf "%s.%s.svc.cluster.local" (default .host .r.host) .ns }}
        port:
          number: {{ .r.port }}
  timeout: {{ .r.timeout }}
  retries:
    attempts: {{ .r.attempts }}
    {{- if gt (int .r.attempts) 0 }}
    perTryTimeout: {{ .r.perTryTimeout }}
    retryOn: {{ .r.retryOn | quote }}
    backoff: {{ default "25ms" .r.backoff }}
    {{- end }}
{{- end -}}
