# Runbook: Argo CD hub unavailable (PRD scenario 6)

The ap-south-1 Argo CD is both a regional instance and the hub that manages the Argo CD **configuration** of the other two. It holds no unique state. While it is down, eu-north-1 and us-east-2 keep syncing, deploying and self-healing; only changes to Argo CD's own configuration wait.

| Target | Value |
| --- | --- |
| Hub rebuilt | 1 hour |
| Effect on deployments elsewhere | none |

## Restart first

```bash
aws ssm start-session --region ap-south-1 --target <k3s-server-instance-id>
sudo k3s kubectl -n argocd get pods
sudo k3s kubectl -n argocd rollout restart deployment,statefulset
```

If the k3s server itself is the problem, see [k3s cluster loss](./k3s-cluster-loss.md).

## Re-apply the bootstrap

The Terraform `k3s-bootstrap` layer delivers Argo CD through Systems Manager, so re-applying is safe:

```bash
aws ssm send-command --region ap-south-1 \
  --document-name xelta-prod-aps1-k3s-bootstrap-apply \
  --targets Key=tag:NodeGroup,Values=xelta-<env>-<short>-k3s-server
```

## Hub cluster is gone

Apply the hub overlay (`bootstrap/ap-south-1`) to the eu-north-1 instance through the GitOps repository, run the `k3s-bootstrap` layer for the replacement ap-south-1 cluster, then move the hub overlay back.

## Check

`argocd app list` shows `root` and the per-region `argocd-config` applications Healthy and Synced; the Grafana Argo CD dashboard shows all three instances.
