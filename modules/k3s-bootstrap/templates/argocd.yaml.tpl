# Applied by k3s' manifest controller. Argo CD installs from the pinned chart; the
# root Application then takes over everything else from Git.
apiVersion: v1
kind: Namespace
metadata:
  name: argocd
  labels:
    pod-security.kubernetes.io/enforce: baseline
---
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: argo-cd
  namespace: kube-system
spec:
  repo: https://argoproj.github.io/argo-helm
  chart: argo-cd
  version: "${chart_version}"
  targetNamespace: argocd
  createNamespace: false
  valuesContent: |-
    global:
      domain: argocd.${region}.platform.internal
%{ if image_registry != "" ~}
      image:
        repository: ${image_registry}/argoproj/argocd
%{ endif ~}
    configs:
      cm:
        admin.enabled: "${admin_enabled}"
        application.resourceTrackingMethod: annotation
        timeout.reconciliation: 180s
%{ if oidc_issuer != "" ~}
        oidc.config: |
          name: SSO
          issuer: ${oidc_issuer}
          clientID: argocd
          requestedScopes: ["openid", "profile", "email", "groups"]
%{ endif ~}
      params:
        server.insecure: "true"
      rbac:
        policy.default: role:readonly
    dex:
      enabled: false
    notifications:
      enabled: true
    server:
      service:
        type: ClusterIP
    controller:
      resources:
        requests: { cpu: 100m, memory: 512Mi }
        limits: { memory: 512Mi }
    repoServer:
      resources:
        requests: { cpu: 50m, memory: 256Mi }
        limits: { memory: 256Mi }
    server:
      resources:
        requests: { cpu: 50m, memory: 128Mi }
        limits: { memory: 128Mi }
    redis:
      resources:
        requests: { cpu: 50m, memory: 64Mi }
        limits: { memory: 64Mi }
