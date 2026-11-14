# k8s: GitOps with Argo CD (Valkey + the k3s services)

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

## How deployments work

Each region's k3s cluster runs its own **Argo CD**, which syncs this repo's `main`
branch (read-only deploy key). There is no CD pipeline for k3s: **merging to main
is the deployment.** Argo CD self-heals drift, and it prunes what you delete from git.

```
k8s/argocd/root           (Helm) app of apps, per env + region
 |- Application platform  -> k8s/charts/platform     + values-<env>.yaml       (Valkey)
 `- ApplicationSet apps   -> one Application per k8s/apps/<app>/values-<env>.yaml
                             -> k8s/charts/xelta-service + apps/<app>/values.yaml + values-<env>.yaml
                                (image.registry = the region's ECR, set by the root app)
```

| Path | What |
|---|---|
| `charts/xelta-service` | One Helm chart for every k3s service (API, optional workers, Service/NodePort, HPA, PDB) |
| `charts/platform` | Valkey 9.1 (AOF, `noeviction`, data on the server's persistent EBS volume); `values-<env>.yaml` sizes it |
| `apps/<app>/values.yaml` | The app's settings |
| `apps/<app>/values-<env>.yaml` | Enables the app in that env, and pins its `image.tag` |
| `argocd/root` | The app of apps (above) |
| `argocd/bootstrap/argocd-values.yaml` | Argo CD's own Helm values (chart pinned in the bootstrap workflow) |

### Releasing a k3s service
1. Actions → `build-image` → service + ref (branch or commit). The image is pushed to every
   region's ECR, tagged with the 12-char commit; the run summary shows the tag.
2. PR: set `image.tag` in `k8s/apps/<app>/values-<env>.yaml`. Merge, and every region's
   Argo CD rolls it out (within about 2 minutes).

Rollback = revert the PR.

### ECS services (Kong, FE, BE)
Argo CD manages Kubernetes only. ECS images are `image_tag` in
`envs/<env>/terraform.tfvars` (build with `build-image`, PR the tag, `terraform-deploy` applies).
`service = kong, ref = 3.9.4` mirrors the official Kong image instead of building.

### First-time setup per region (once)
1. Actions → `argocd-bootstrap` (environment, region). It creates the Valkey password,
   generates a deploy key on the server, installs Argo CD (k3s helm-controller) and the
   root app. Re-run it to upgrade Argo CD.
2. Add the printed **public** key to this repo as a **read-only** deploy key
   (Settings → Deploy keys, one per region). Argo CD starts syncing on its own.

### Argo CD UI (not exposed publicly)
```sh
IID=<k3s server instance id>; IP=<its private IP>
aws ssm start-session --region <region> --target "$IID" \
  --document-name AWS-StartPortForwardingSessionToRemoteHost \
  --parameters "host=$IP,portNumber=30090,localPortNumber=8080"
# open http://localhost:8080 - user admin, password:
#   k3s kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
```

## Secrets / runtime config

Values never go through git or Terraform. **Actions → `env-sync`** (environment, region)
writes every region's config and restarts the services:

| Service | Where it lands | App values from (GitHub environment secret) |
|---|---|---|
| frontend | `s3://<name>-env-<account>/frontend.env` (ECS env file) | `FRONTEND_ENV` |
| backend | `s3://<name>-env-<account>/backend.env` | `BACKEND_ENV` |
| xelta-view | Secret `apps/xelta-view-env` | `XELTA_VIEW_ENV` |

Each secret is optional and holds the app's whole `.env` (multi-line `KEY=VALUE`).
Settings → Environments → `<env>` → add or update the secret, then re-run `env-sync`.

`env-sync` adds the infra-owned values itself, per region:
- **Valkey:** `REDIS_URL`, `NOTIF_REDIS_*` (the BE via `server.<name>.k3s.internal:30379`,
  xelta-view via `valkey.platform:6379`; both use notification DB 7, so they share
  `notification-queue`). These always override the secret.
- **`PMT_REDIS_*`** points at Valkey unless `BACKEND_ENV` sets it (payment queue).
- **`PROXY_SHARED_KEY`** (FE ↔ BE) and **`RATE_LIMIT_IP_SECRET`** are generated once per region
  and kept on re-runs, unless the secrets set them.

The Valkey password is generated by `argocd-bootstrap` and stays in the cluster:

```sh
k3s kubectl -n platform get secret valkey-auth -o jsonpath='{.data.password}' | base64 -d
```

Optional GCP key file for xelta-view (not handled by `env-sync`):
`k3s kubectl -n apps create secret generic xelta-view-gcp --from-file=xelta-gcp.json`

## Adding a service

1. Add its ECR repo to `ecr.repositories` in the env's tfvars (apply).
2. Add it to the `service` choices in `.github/workflows/build-image.yml` (arm64 for k3s), build it.
3. Create its Secret `<name>-env` in each region (or extend `env-sync`).
4. Add `apps/<name>/values.yaml` (port, health path, resources, `service.nodePort` if Kong
   routes to it) and `apps/<name>/values-<env>.yaml` (`image.tag`). Argo CD deploys it on merge.
5. If public: a `gateway_routes` entry (`upstream = "k3s:<nodePort>"`) in the env's tfvars, then apply.
