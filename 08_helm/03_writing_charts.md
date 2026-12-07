# Writing Helm Charts
> Module 08 · Lesson 03 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Chart Structure](#chart-structure)
- [Chart.yaml](#chartyaml)
- [values.yaml](#valuesyaml)
- [Templates and Go Templating](#templates-and-go-templating)
- [Template Rendering Pipeline](#template-rendering-pipeline)
- [Built-in Objects](#built-in-objects)
- [Template Functions and Pipelines](#template-functions-and-pipelines)
- [Named Templates with _helpers.tpl](#named-templates-with-_helperstpl)
- [Conditional Logic and Loops](#conditional-logic-and-loops)
- [NOTES.txt](#notestxt)
- [Chart Dependencies](#chart-dependencies)
- [Chart Versioning and Dependencies](#chart-versioning-and-dependencies)
- [Testing Charts](#testing-charts)
- [Packaging and Publishing](#packaging-and-publishing)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

Writing your own Helm chart lets you package your application with all its Kubernetes resources, make it configurable through values, and share it with your team or the community. This lesson builds a complete chart from scratch.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Chart Structure

```
mychart/
├── Chart.yaml          # Chart metadata (name, version, description)
├── values.yaml         # Default configuration values
├── .helmignore         # Files to exclude when packaging
├── charts/             # Chart dependencies (sub-charts; created by helm dependency build)
└── templates/          # Kubernetes manifest templates
    ├── _helpers.tpl    # Named templates and helpers
    ├── configmap.yaml
    ├── deployment.yaml
    ├── hpa.yaml        # Rendered only when autoscaling.enabled=true
    ├── ingress.yaml    # Rendered only when ingress.enabled=true
    ├── service.yaml
    ├── serviceaccount.yaml
    ├── NOTES.txt       # Post-install instructions
    └── tests/
        └── test-connection.yaml   # helm test hook
```

The complete chart lives in [`labs/mychart`](labs/mychart). The `charts/` directory is not committed; Helm creates it when you add dependencies.

Create a new chart skeleton:
```bash
helm create mychart
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Chart.yaml

```yaml
# mychart/Chart.yaml
apiVersion: v2                # Chart API version (used by Helm 3 and Helm 4)
name: mychart
description: A sample k3s course Helm chart
type: application             # or "library" for shared templates

# Chart version (semver) — bump when chart templates change
version: 0.1.0

# App version — the version of the application being packaged
appVersion: "1.30.6"          # also the default image tag when image.tag is empty

# Optional metadata
home: https://github.com/myorg/mychart
sources:
  - https://github.com/myorg/mychart
maintainers:
  - name: Your Name
    email: you@example.com
keywords:
  - nginx
  - web
annotations:
  category: WebServer
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## values.yaml

```yaml
# mychart/values.yaml
# Default values — users override with --values or --set

replicaCount: 1

image:
  # Unprivileged nginx: runs as a non-root user and listens on 8080.
  repository: nginxinc/nginx-unprivileged
  # If tag is empty, the template falls back to Chart.appVersion (1.30.6).
  tag: "1.30.6-alpine"
  pullPolicy: IfNotPresent

# Override the chart name / the full resource name
nameOverride: ""
fullnameOverride: ""

serviceAccount:
  # Create a ServiceAccount for the pods
  create: true
  # If empty and create=true, the fullname is used; if create=false, "default"
  name: ""
  annotations: {}

# Pod-level and container-level security settings (nginx-unprivileged runs as uid 101)
podSecurityContext:
  runAsNonRoot: true
  runAsUser: 101
  runAsGroup: 101
  fsGroup: 101
  seccompProfile:
    type: RuntimeDefault

securityContext:
  allowPrivilegeEscalation: false
  capabilities:
    drop:
      - ALL

service:
  type: ClusterIP
  port: 80          # port exposed by the Service; forwards to the container port below

ingress:
  enabled: false
  className: traefik
  host: chart.example.com
  tls: false
  tlsSecret: ""

resources:
  requests:
    cpu: 100m
    memory: 128Mi
  limits:
    cpu: 200m
    memory: 256Mi

autoscaling:
  enabled: false
  minReplicas: 1
  maxReplicas: 10
  targetCPUUtilizationPercentage: 80

config:
  # Rendered into a ConfigMap and injected as the LOG_LEVEL environment variable
  logLevel: info
  # Container port (nginx-unprivileged listens on 8080)
  appPort: 8080

# Optional extra environment variables
# extraEnv:
#   MY_VAR: "my-value"
#   ANOTHER_VAR: "another-value"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Templates and Go Templating

Templates use Go's `text/template` syntax extended by Helm's Sprig library.

```yaml
# mychart/templates/deployment.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ include "mychart.fullname" . }}
  labels:
    {{- include "mychart.labels" . | nindent 4 }}
spec:
  {{- if not .Values.autoscaling.enabled }}
  replicas: {{ .Values.replicaCount }}
  {{- end }}
  selector:
    matchLabels:
      {{- include "mychart.selectorLabels" . | nindent 6 }}
  template:
    metadata:
      annotations:
        # Roll the pods when the ConfigMap content changes
        checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
      labels:
        {{- include "mychart.selectorLabels" . | nindent 8 }}
    spec:
      serviceAccountName: {{ include "mychart.serviceAccountName" . }}
      securityContext:
        {{- toYaml .Values.podSecurityContext | nindent 8 }}
      containers:
      - name: {{ .Chart.Name }}
        securityContext:
          {{- toYaml .Values.securityContext | nindent 10 }}
        image: "{{ .Values.image.repository }}:{{ .Values.image.tag | default .Chart.AppVersion }}"
        imagePullPolicy: {{ .Values.image.pullPolicy }}
        ports:
        - name: http
          containerPort: {{ .Values.config.appPort }}
          protocol: TCP
        envFrom:
        - configMapRef:
            name: {{ include "mychart.fullname" . }}
        {{- if .Values.extraEnv }}
        env:
        {{- range $key, $value := .Values.extraEnv }}
        - name: {{ $key }}
          value: {{ $value | quote }}
        {{- end }}
        {{- end }}
        livenessProbe:
          httpGet:
            path: /
            port: http
          initialDelaySeconds: 10
          periodSeconds: 30
        readinessProbe:
          httpGet:
            path: /
            port: http
          initialDelaySeconds: 5
          periodSeconds: 10
        resources:
          {{- toYaml .Values.resources | nindent 10 }}
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Template Rendering Pipeline

Helm's template rendering is a multi-stage pipeline. Values from multiple sources are merged before being passed to the Go template engine, which produces the final Kubernetes manifests:

```mermaid
graph LR
    CY["Chart.yaml<br/>(name, version,<br/>appVersion)"]
    VY["values.yaml<br/>(chart defaults)"]
    UV["User values<br/>(--values file<br/>+ --set flags)"]
    TM["templates/<br/>(Go template files)"]
    TE["Go Template Engine<br/>(+ Sprig functions)"]
    RM["Rendered YAML<br/>manifests"]
    KA["kubectl apply<br/>to Kubernetes API"]

    CY --> TE
    VY -->|"base values"| MERGE["Merge Layer"]
    UV -->|"overrides"| MERGE
    MERGE --> TE
    TM --> TE
    TE --> RM --> KA

    style TE fill:#6366f1,color:#fff
    style MERGE fill:#f59e0b,color:#fff
    style RM fill:#22c55e,color:#fff
```

The merge layer applies values in strict precedence order: chart defaults (`values.yaml`) < user values file (`--values`) < `--set` flags. The `--set` flags always win. This means you can ship sensible defaults in `values.yaml`, allow operators to customise via a values file, and allow CI pipelines to inject final overrides via `--set` without modifying any files.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Built-in Objects

| Object | Content |
|--------|---------|
| `.Values` | Merged values (defaults + user overrides) |
| `.Chart` | Contents of `Chart.yaml` |
| `.Release.Name` | Release name (e.g., `my-nginx`) |
| `.Release.Namespace` | Install namespace |
| `.Release.IsInstall` | `true` on first install |
| `.Release.IsUpgrade` | `true` on upgrade |
| `.Files` | Non-template files in the chart |
| `.Capabilities.KubeVersion` | Kubernetes version info |

```yaml
# Examples
{{ .Release.Name }}-{{ .Chart.Name }}          # my-nginx-mychart
{{ .Values.image.repository }}:{{ .Values.image.tag }}  # nginxinc/nginx-unprivileged:1.30.6-alpine
{{ .Chart.AppVersion }}                          # 1.30.6
{{ .Release.Namespace }}                         # default
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Template Functions and Pipelines

```yaml
# String functions
{{ .Values.name | upper }}           # MYAPP
{{ .Values.name | lower }}           # myapp
{{ .Values.name | quote }}           # "myapp"
{{ .Values.name | trunc 63 }}        # truncate to 63 chars
{{ .Values.name | trimSuffix "-" }}  # remove trailing dash

# Default values
{{ .Values.image.tag | default .Chart.AppVersion }}
{{ .Values.config.logLevel | default "info" }}

# Type conversion
{{ .Values.port | toString }}
{{ .Values.replicaCount | int }}

# YAML formatting
{{- toYaml .Values.resources | nindent 10 }}
# Produces:
#           requests:
#             cpu: 100m
#             memory: 128Mi

# Required (fail if not set)
{{ required "A valid .Values.host entry required!" .Values.ingress.host }}

# Indent and nindent
{{ "some: yaml" | indent 4 }}   # indents all lines 4 spaces
{{ "some: yaml" | nindent 4 }}  # adds newline then indents
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Named Templates with _helpers.tpl

```yaml
# mychart/templates/_helpers.tpl

{{/*
Expand the name of the chart.
*/}}
{{- define "mychart.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
Truncate at 63 chars because some Kubernetes name fields are limited to this.
*/}}
{{- define "mychart.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart label value: name-version.
*/}}
{{- define "mychart.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels applied to all resources.
*/}}
{{- define "mychart.labels" -}}
helm.sh/chart: {{ include "mychart.chart" . }}
{{ include "mychart.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels — used in matchLabels and pod template labels.
*/}}
{{- define "mychart.selectorLabels" -}}
app.kubernetes.io/name: {{ include "mychart.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Name of the ServiceAccount to use.
*/}}
{{- define "mychart.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "mychart.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}
```

Use with `{{ include "mychart.fullname" . }}`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Conditional Logic and Loops

```yaml
# Conditional: optional ingress
{{- if .Values.ingress.enabled }}
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: {{ include "mychart.fullname" . }}
spec:
  ingressClassName: {{ .Values.ingress.className }}
  rules:
  - host: {{ .Values.ingress.host }}
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: {{ include "mychart.fullname" . }}
            port:
              number: {{ .Values.service.port }}
{{- if .Values.ingress.tls }}
  tls:
  - hosts: [{{ .Values.ingress.host | quote }}]
    secretName: {{ .Values.ingress.tlsSecret | default (printf "%s-tls" (include "mychart.fullname" .)) }}
{{- end }}
{{- end }}
```

```yaml
# Range loop: render a container env list from a map value
{{- if .Values.extraEnv }}
env:
{{- range $key, $value := .Values.extraEnv }}
- name: {{ $key }}
  value: {{ $value | quote }}
{{- end }}
{{- end }}
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## NOTES.txt

Printed to stdout after `helm install`:

```
# mychart/templates/NOTES.txt
1. Get the application URL by running these commands:
{{- if .Values.ingress.enabled }}
  http{{ if .Values.ingress.tls }}s{{ end }}://{{ .Values.ingress.host }}/
{{- else if contains "NodePort" .Values.service.type }}
  export NODE_PORT=$(kubectl get svc {{ include "mychart.fullname" . }} \
    --namespace {{ .Release.Namespace }} \
    -o jsonpath="{.spec.ports[0].nodePort}")
  export NODE_IP=$(kubectl get nodes \
    -o jsonpath="{.items[0].status.addresses[0].address}")
  echo "Visit: http://$NODE_IP:$NODE_PORT"
{{- else if contains "ClusterIP" .Values.service.type }}
  export POD_NAME=$(kubectl get pods \
    --namespace {{ .Release.Namespace }} \
    -l "app.kubernetes.io/name={{ include "mychart.name" . }},app.kubernetes.io/instance={{ .Release.Name }}" \
    -o jsonpath="{.items[0].metadata.name}")
  kubectl port-forward --namespace {{ .Release.Namespace }} $POD_NAME 8080:{{ .Values.config.appPort }}
  echo "Visit: http://127.0.0.1:8080"
{{- end }}

2. Check the deployment status:
  kubectl get all --namespace {{ .Release.Namespace }} -l "app.kubernetes.io/instance={{ .Release.Name }}"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Chart Dependencies

```yaml
# Chart.yaml — declare dependencies
dependencies:
- name: podinfo
  version: "6.17.0"
  repository: oci://ghcr.io/stefanprodan/charts
  condition: podinfo.enabled      # only install if values.podinfo.enabled=true
```

> **Note:** OCI repositories (`oci://`) are used above; classic repositories use an `https://` URL. Bitnami's public chart catalog changed in 2025 (free versioned images moved to `docker.io/bitnamilegacy` without updates, and the maintained charts and images sit behind Bitnami Secure Images), so this course does not use `charts.bitnami.com` for new work. For PostgreSQL on Kubernetes consider the CloudNativePG operator or an official image.

```bash
# Download dependencies into charts/
helm dependency update mychart

# List dependencies
helm dependency list mychart
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Chart Versioning and Dependencies

Chart versioning follows semver and separates two concerns: the chart's own version (template changes) and the application version being packaged. Getting this right matters when publishing charts to a registry or sharing with a team:

```mermaid
flowchart TD
    CY["Chart.yaml<br/>version: 0.2.0 (chart semver)<br/>appVersion: 2.1.4 (app semver)"]

    DEP["dependencies:<br/>- podinfo 6.17.0"]

    CY --> DEP
    DEP -->|"helm dependency update"| LOCK["Chart.lock<br/>(pinned exact versions<br/>+ checksums)"]
    LOCK -->|"helm dependency build"| CHARTSDIR["charts/<br/>podinfo-6.17.0.tgz"]

    CHARTSDIR --> RENDER["helm template / install<br/>renders parent + sub-charts"]

    NOTE1["Bump chart version when:<br/>- templates change<br/>- default values change<br/>- dependencies change"]
    NOTE2["Bump appVersion when:<br/>- the packaged app<br/>  releases a new version"]

    CY -.-> NOTE1
    CY -.-> NOTE2

    style CY fill:#6366f1,color:#fff
    style LOCK fill:#f59e0b,color:#fff
    style CHARTSDIR fill:#22c55e,color:#fff
```

`Chart.lock` should be committed to version control — it guarantees reproducible builds by pinning sub-chart versions and their checksums. Running `helm dependency update` regenerates `Chart.lock` from the `dependencies` spec and downloads fresh archives. Running `helm dependency build` (faster) downloads exactly what `Chart.lock` specifies without re-resolving versions.

When you increment `version` in `Chart.yaml`, Helm treats the next `helm upgrade` as a new chart version, and that revision appears in `helm history`. When you only increment `appVersion`, the chart revision counter still increments on upgrade, but users can see the app version change in `helm list`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Testing Charts

Run these from the `08_helm/` directory, where the chart lives in `labs/mychart`.

```bash
cd ~/course_k3s/08_helm

# Lint (syntax check)
helm lint labs/mychart

# Render templates locally (no cluster needed)
helm template my-release labs/mychart --values labs/values-override.yaml

# Dry-run against cluster (validates against API)
helm install my-release labs/mychart \
  --values labs/values-override.yaml \
  --dry-run=server --debug

# Run helm tests (tests are pods that run and exit 0). --wait: the test pod
# needs the app to be ready first
helm upgrade --install my-release labs/mychart --values labs/values-override.yaml \
  --wait --timeout 120s
helm test my-release
helm uninstall my-release
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Packaging and Publishing

Run from the `08_helm/` directory. The package and index go to a temporary folder, so nothing is written into the course repo.

```bash
cd ~/course_k3s/08_helm
PKG=$(mktemp -d)

# Package into a .tgz archive
helm package labs/mychart -d "$PKG"
# Creates: $PKG/mychart-0.1.0.tgz

# Create/update a chart repository index (for a classic HTTP chart repo)
helm repo index "$PKG" --url https://charts.example.com
cat "$PKG/index.yaml"

# Install from the local package into its own namespace, then remove it
helm install my-release "$PKG/mychart-0.1.0.tgz" \
  --namespace helm-pkg --create-namespace --values labs/values-override.yaml
helm list -n helm-pkg
helm uninstall my-release -n helm-pkg
kubectl delete namespace helm-pkg --ignore-not-found
```

Pushing to an OCI registry needs an account there. Only if you have one, set your user, a token and your organisation, then push. The token is read from stdin so it stays out of shell history and `ps` output:

```bash
( GHCR_USER="REPLACE_ME"; GHCR_ORG="REPLACE_ME"
if [ "$GHCR_USER" = REPLACE_ME ] || [ "$GHCR_ORG" = REPLACE_ME ]; then
  echo "Skipped: set GHCR_USER and GHCR_ORG first"; exit 0
fi
read -rsp "GHCR token: " GHCR_TOKEN; echo
[ -n "$GHCR_TOKEN" ] || { echo "No token given; nothing pushed"; exit 0; }
echo "$GHCR_TOKEN" | helm registry login ghcr.io -u "$GHCR_USER" --password-stdin &&
  helm push "$PKG/mychart-0.1.0.tgz" "oci://ghcr.io/$GHCR_ORG/charts"
)
```

When you are done, remove the package folder:

```bash
rm -rf "$PKG"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

The `labs/mychart/` directory contains a complete working chart skeleton. Try:

```bash
cd ~/course_k3s/08_helm

# Lint
helm lint labs/mychart

# Render templates
helm template demo labs/mychart --values labs/values-override.yaml

# Install (upgrade --install: safe to run again). --wait: helm test below
# needs the app to be ready
helm upgrade --install demo labs/mychart \
  --namespace helm-lab \
  --create-namespace \
  --values labs/values-override.yaml \
  --wait --timeout 120s

# Verify
kubectl get all -n helm-lab
helm test demo -n helm-lab      # runs templates/tests/test-connection.yaml (busybox wget)

# Try autoscaling (HPA needs the metrics-server that k3s bundles)
helm upgrade demo labs/mychart -n helm-lab \
  --values labs/values-override.yaml --set autoscaling.enabled=true
kubectl get hpa -n helm-lab

# Try upgrading with ingress enabled
helm upgrade demo labs/mychart \
  --namespace helm-lab \
  --values labs/values-override.yaml \
  --set ingress.enabled=true \
  --set ingress.host=helm-demo.example.com   # not demo.example.com: Module 07's lab uses that host

# Uninstall
helm uninstall demo -n helm-lab
kubectl delete namespace helm-lab --ignore-not-found
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [Helm — Chart Template Guide](https://helm.sh/docs/chart_template_guide/)
- [Helm — Charts](https://helm.sh/docs/topics/charts/)
- [Helm — Best Practices](https://helm.sh/docs/chart_best_practices/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*
