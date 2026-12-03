# Bind Traefik's HTTPS entrypoint to port 443 of the k3s server node, on its private
# address, which is where Kong and k3s.<zone> point. servicelb is disabled, so
# without this nothing listens there.
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: traefik
  namespace: kube-system
spec:
  valuesContent: |-
    nodeSelector:
      node-role.platform/server: "true"
    # k3s never gets a load balancer or a public address: the Service stays in-cluster,
    # and there is no load balancer status to copy onto Ingress objects.
    service:
      type: ClusterIP
    providers:
      kubernetesIngress:
        publishedService:
          enabled: false
    ports:
      websecure:
        hostPort: 443
    # One replica holds the host port, so the old pod must stop before the new one starts.
    updateStrategy:
      type: RollingUpdate
      rollingUpdate:
        maxSurge: 0
        maxUnavailable: 1
