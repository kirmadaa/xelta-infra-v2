# Runbook: k3s server or cluster loss (PRD scenario 8)

Each region has **one** k3s server. Losing it stops every k3s-hosted service in that region, but not ECS. The regional health endpoint includes a canary route into k3s, so Cloudflare drains the region within about 5 minutes (NFR-6). Replacement is automatic; this runbook is for when it does not work.

| Target | Value |
| --- | --- |
| Traffic out of the region | 5 minutes |
| Server replaced, workloads back | 15 minutes with state intact (AC-10) |
| etcd recovery point | up to 1 hour (hourly snapshots); manifests are in Git, so nothing else is lost |

## A. Instance lost (the usual case): do nothing, then verify

The ASG (`xelta-prod-<short>-k3s-server`, exactly one instance) terminates the failed instance and launches a replacement. User data re-attaches the persistent data volume, reuses the fixed private IP, mounts `/var/lib/rancher` and starts k3s with its existing etcd.

```bash
aws autoscaling describe-auto-scaling-groups --region <region> \
  --auto-scaling-group-names xelta-prod-<short>-k3s-server \
  --query 'AutoScalingGroups[0].Instances[].{id:InstanceId,state:LifecycleState,health:HealthStatus}'

# Shell on the server (no SSH; Session Manager only)
aws ssm start-session --region <region> --target <instance-id>
sudo k3s kubectl get nodes
sudo journalctl -u k3s -n 100 --no-pager
```

If the new instance is up but k3s is not: read `/var/log/node-prelude.log` (volume attach and mount) first.

| Symptom in `/var/log/node-prelude.log` | Cause | Fix |
| --- | --- | --- |
| `data volume did not appear` | Volume still attached to the dead instance | `aws ec2 detach-volume --volume-id <id> --force`, then reboot the new instance |
| `AccessDenied` on `ec2:AttachVolume` | Instance role lost its tag condition | Check the instance carries `Component=k3s-server` |
| k3s starts but etcd is empty | Volume was recreated (see B) | Restore a snapshot |

When the server is back: check Cloudflare returned the pool, `kubectl get pods -A | grep -v Running`, and the Argo CD applications are Healthy.

## B. Volume or AZ lost

The data volume lives in one AZ. If the AZ is gone:

1. **Move the server.** In the region's `k3s` root set `server_subnet_index` to another AZ (1 or 2) through a pull request and apply. This creates a new empty data volume and a server with a **new fixed IP** in that subnet; the `k3s` and `loki` DNS names, the agents' join address and Kong's upstream name follow automatically.
2. **Restore etcd** from the latest snapshot (hourly, in `s3://<etcd bucket>/<cluster>/`):

```bash
aws ssm start-session --region <region> --target <new-instance-id>
sudo systemctl stop k3s
sudo k3s server --cluster-reset \
  --cluster-reset-restore-path=<snapshot-file-name> \
  --etcd-s3 --etcd-s3-bucket=<etcd-bucket> --etcd-s3-folder=<cluster-name> --etcd-s3-region=<region>
sudo systemctl start k3s
```

3. Agents rejoin on their own. Workloads are reconciled from Git by Argo CD.
4. Re-run the `k3s-bootstrap` apply if Argo CD did not come back (the SSM document is idempotent).

## C. Cluster state unrecoverable (no snapshot)

Rebuild: destroy and recreate the `k3s` root (state is ephemeral by design), apply `k3s-bootstrap`, and let Argo CD sync everything from Git. Secrets come back through External Secrets. Only data held in PersistentVolumes is lost, and application state belongs in PostgreSQL, Valkey or S3 (PRD s9).

## Quarterly rehearsal (PRD s23 rule 5)

In prep: terminate the server, time recovery against the 15-minute target; restore a snapshot into a fresh server; record both numbers.
