# Bind Traefik's HTTPS entrypoint to port 443 of the k3s server node. servicelb and
# the cloud controller are disabled, so the LoadBalancer Service never gets an address
# and nothing would listen on the server IP that Kong and k3s.<zone> point at.
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: traefik
  namespace: kube-system
spec:
  valuesContent: |-
    nodeSelector:
      node-role.platform/server: "true"
    ports:
      websecure:
        hostPort: 443
    # One replica holds the host port, so the old pod must stop before the new one starts.
    updateStrategy:
      type: RollingUpdate
      rollingUpdate:
        maxSurge: 0
        maxUnavailable: 1
