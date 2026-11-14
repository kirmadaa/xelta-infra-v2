# k8s: Kong, Valkey and the k3s services

```
Cloudflare -> ALB (per region) -> Kong proxy (NodePort 30080 on every k3s node)
                                    |- app.*   -> frontend.ecs.internal:3000  (ECS, Cloud Map)
                                    |- api.*   -> backend.ecs.internal:5000   (ECS, Cloud Map)
                                    `- <svc>.* -> k3s Service (apps namespace)
Valkey (queue/cache, k3s server node):
  k3s pods:  valkey.platform.svc.cluster.local:6379
  ECS tasks: server.<name>.k3s.internal:30379  (e.g. server.xelta-prod-aps1.k3s.internal)
```

`ecs.edge.mode = "kong"` in tfvars makes the ALB forward everything to Kong.
Kong's readiness endpoint on NodePort 30100 is the ALB health check.

## Layout

| Path | What |
|---|---|
| `platform/kong.yaml` | Kong Gateway 3.9 (DB-less) + Kong Ingress Controller, as a k3s `HelmChart` |
| `platform/valkey.yaml` | Valkey 9.1, AOF on, `noeviction`, data on the server's persistent EBS volume |
| `platform/edge.yaml` | Kong routes to the ECS FE/BE (`ExternalName` services + Ingress) |
| `charts/xelta-service` | One Helm chart for every k3s service (API, optional workers, HPA, PDB, Kong Ingress) |
| `apps/<app>/values.yaml` | The app's settings; `values-<env>.yaml` enables it in that env |
| `envs/<env>.env` | Hostnames, NodePorts and Valkey sizing for `platform/*.yaml` |

## Deploy

1. **Image:** Actions → `build-image` → service + ref. The image is pushed to every
   region's ECR, tagged with the commit (12 chars). The run summary shows the tag.
   - ECS services: set `image_tag` in `envs/<env>/terraform.tfvars`, then `terraform-deploy`.
   - k3s services: Actions → `k8s-deploy` → `apps = "xelta-view=<tag>"`.
2. **Platform** (Kong, Valkey, routes): `k8s-deploy` with `platform` checked. Safe to re-run.

`k8s-deploy` renders the manifests (`scripts/k8s-render.sh`), uploads them to the
region's `xelta-<env>-<short>-k3s-<account>` bucket, and the k3s server copies them
into `/var/lib/rancher/k3s/server/manifests` (applied automatically, re-applied
after a reboot). Then it waits for the rollouts.

## Secrets

Values never go through git or Terraform.

**k3s services:** one Secret per app in the `apps` namespace, from the app's `.env`:

```sh
aws ssm start-session --region <region> --target <k3s server instance id>
sudo -i
k3s kubectl -n apps create secret generic xelta-view-env --from-env-file=/root/xelta-view.env
k3s kubectl -n apps create secret generic xelta-view-gcp --from-file=xelta-gcp.json   # optional
# update later: add --dry-run=client -o yaml | k3s kubectl apply -f -
# then: k3s kubectl -n apps rollout restart deployment/xelta-view
```

**ECS services (FE/BE):** upload `<service>.env` (KEY=VALUE) to the region's env bucket.
Tasks read it at start, so restart the service after changing it:

```sh
aws s3 cp frontend.env s3://xelta-prod-aps1-env-<account>/frontend.env
aws ecs update-service --region ap-south-1 --cluster xelta-prod-aps1 --service frontend --force-new-deployment
```

The FE replaces `http://APP_NEXT_PUBLIC_*_PLACEHOLDER` with `NEXT_PUBLIC_*` values
from this file at start, so one image serves every region.

**Valkey password:** generated on the first platform deploy, kept in the cluster:

```sh
k3s kubectl -n platform get secret valkey-auth -o jsonpath='{.data.password}' | base64 -d
```

Use it in `REDIS_URL` (and `NOTIF_REDIS_*` etc.): `redis://default:<password>@<host>:<port>/0`.

## Adding a service

1. Add its ECR repo to `ecr.repositories` in the env's tfvars (apply).
2. Add it to the `service` choices in `.github/workflows/build-image.yml` (arm64 for k3s).
3. Create `apps/<name>/values.yaml` (port, health path, resources, `ingress`) and
   `apps/<name>/values-<env>.yaml` (host).
4. Create its Secret, build, `k8s-deploy` with `apps = "<name>=<tag>"`.
