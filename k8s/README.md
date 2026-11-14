# k8s: Valkey and the k3s services

```
Cloudflare -> ALB (per region) -> Kong (ECS service "kong", min 2 On-Demand tasks, multi-AZ)
                                    |- app.*   -> frontend.ecs.internal:3000   (ECS, Cloud Map)
                                    |- api.*   -> backend.ecs.internal:5000    (ECS, Cloud Map)
                                    `- agent.* -> server.<name>.k3s.internal:30081 -> xelta-view (k3s)
Valkey (queue/cache, k3s server node):
  k3s pods:  valkey.platform.svc.cluster.local:6379
  ECS tasks: server.<name>.k3s.internal:30379  (e.g. server.xelta-prod-aps1.k3s.internal)
```

Kong runs on ECS next to the FE/BE, so the gateway stays up even if the k3s node goes down.
Its routes are `gateway_routes` in `envs/<env>/terraform.tfvars`. Terraform renders them
into Kong's DB-less config for each region, so a route change is a PR plus `terraform-deploy`.
A k3s service is exposed to Kong with a fixed NodePort (`service.nodePort` in its values).

**NodePort allocations** (keep unique per cluster):

| Port | Service |
|---|---|
| 30081 | xelta-view |
| 30379 | Valkey (for ECS tasks) |

## Layout

| Path | What |
|---|---|
| `platform/valkey.yaml` | Valkey 9.1: AOF on, `noeviction`, data on the server's persistent EBS volume |
| `platform/namespaces.yaml` | The `apps` namespace |
| `charts/xelta-service` | One Helm chart for every k3s service (API, optional workers, Service/NodePort, HPA, PDB) |
| `apps/<app>/values.yaml` | The app's settings; `values-<env>.yaml` enables it in that env |
| `envs/<env>.env` | Valkey sizing and NodePort for `platform/*.yaml` |

## Deploy

1. **Image:** Actions → `build-image` → service + ref. The image is pushed to every
   region's ECR, tagged with the commit (12 chars). The run summary shows the tag.
   `service = kong, ref = 3.9.4` mirrors the official Kong image instead.
   - ECS services (Kong, FE, BE): set `image_tag` in `envs/<env>/terraform.tfvars`, then `terraform-deploy`.
   - k3s services: Actions → `k8s-deploy` → `apps = "xelta-view=<tag>"`.
2. **Platform** (Valkey): `k8s-deploy` with `platform` checked. Safe to re-run.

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
3. Create `apps/<name>/values.yaml` (port, health path, resources, `service.nodePort`
   if Kong should route to it) and `apps/<name>/values-<env>.yaml`.
4. Add a `gateway_routes` entry (`upstream = "k3s:<nodePort>"`) in the env's tfvars and apply.
5. Create its Secret, build, `k8s-deploy` with `apps = "<name>=<tag>"`.
