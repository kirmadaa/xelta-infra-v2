# k8s: GitOps with Argo CD (Valkey + the k3s services)

```
Cloudflare Worker (nearest region) -> ALB (per region)
  test.xelta.ai    -> frontend (ECS, ALB rule: edge.direct_services)
  testapi.xelta.ai -> Kong (ECS service "kong", min 2 On-Demand tasks, multi-AZ)
                        |- /            -> backend.ecs.internal:5000            (ECS, Cloud Map)
                        |- /agent       -> server.<name>.k3s.internal:30081   -> xelta-view (k3s)
                        `- /<service>   -> server.<name>.k3s.internal:<port>  -> k3s services (table below)
Valkey (one for all regions, see "Global Valkey"):
  k3s pods:  valkey.platform:6379               -> HAProxy -> current primary
  ECS tasks: server.<name>.k3s.internal:30379   -> HAProxy -> current primary
```

Kong runs on ECS next to the FE/BE, so the gateway stays up even if the k3s node goes down.
Its routes are `gateway_routes` in `envs/<env>/terraform.tfvars`. Terraform renders them
into Kong's DB-less config for each region, so a route change is a PR plus `terraform-deploy`.
A k3s service is exposed to Kong with a fixed NodePort (`service.nodePort` in its values).

**Allocations** (keep unique per cluster). NodePort: Kong reaches the service at
`server.<name>.k3s.internal:<port>`. Valkey DB: the app's `REDIS_URL` / `REDIS_DB` / `CELERY_*`
(`redisDb` in its values; DB 0 = BE + xelta-view, 7 = shared notification queue). The public
route strips its prefix: `testapi.xelta.ai/dubbing/x` reaches dubbing as `/x`.

| Service | NodePort | Public route | Valkey DB |
|---|---|---|---|
| Valkey (for ECS tasks) | 30379 | - | - |
| advanced-ai-avatar | 30106 | testapi.xelta.ai/advanced-avatar | 21 |
| ai-avatar | 30101 | testapi.xelta.ai/ai-avatar | 16 |
| ai-video-stitcher | 30107 | testapi.xelta.ai/video-stitcher | 22 |
| ai-voice-cover | 30108 | testapi.xelta.ai/voice-cover | 23 |
| comic-flow | 30109 | testapi.xelta.ai/comic | 24 |
| dubbing | 30110 | testapi.xelta.ai/dubbing | 25 |
| graffiti-generation | 30102 | testapi.xelta.ai/graffiti | 17 |
| homedesign | 30111 | testapi.xelta.ai/homedesign | 26 |
| linkedin-scraping | 30112 | testapi.xelta.ai/linkedin | 27 |
| mix-board | 30113 | testapi.xelta.ai/mix-board | 28 |
| payment-xlt | 30114 (+ gRPC 30115) | testapi.xelta.ai/payment | 29 |
| photo-lab | 30116 | testapi.xelta.ai/photo-lab | 30 |
| reel-app | 30103 | testapi.xelta.ai/reel | 18 |
| virtualtryonsbackend | 30104 | testapi.xelta.ai/vto | 19 |
| website-generator | 30117 | testapi.xelta.ai/website-generator | 31 |
| worker-payment | - | - | 32 |
| xelta-food-partition | 30119 | testapi.xelta.ai/food | 34 |
| xelta-giant | 30120 | testapi.xelta.ai/giant | 35 |
| xelta-ugc | 30105 | testapi.xelta.ai/ugc | 20 |
| xelta-view | 30081 | testapi.xelta.ai/agent | 0 |
| xelta-what-next | 30118 | testapi.xelta.ai/what-next | 33 |
| xlt-ai-influencer | 30124 | testapi.xelta.ai/ai-influencer | 39 |
| xlt-anime-video | 30125 | testapi.xelta.ai/anime | 40 |
| xlt-audio-enhancer | 30126 | testapi.xelta.ai/audio-enhancer | 41 |
| xlt-cinematic-studio | 30127 | testapi.xelta.ai/cinematic | 42 |
| xlt-face-swapper | 30122 | testapi.xelta.ai/face-swap | 37 |
| xlt-microdrama-editable | 30128 | testapi.xelta.ai/microdrama | 43 |
| xlt-outfit-switch | 30123 | testapi.xelta.ai/outfit | 38 |
| xlt-text-to-song | 30129 | - | 44 |
| xlt-virality-predictor | 30130 | testapi.xelta.ai/virality | 45 |
| xlturl-to-add | 30131 | testapi.xelta.ai/url-to-ad | 46 |

`k8s/services.tsv` lists every image: source repo, prod branch, build context and platform.

## Global Valkey

One Valkey for every region (`valkey.global` in `charts/platform`, `global_valkey` in tfvars):

```
Mumbai  server.xelta-prod-aps1.k3s.internal:6380  primary   (all writes)
Paris   server.xelta-prod-euw3.k3s.internal:6380  replica   (promoted first if Mumbai fails)
N. Va.  server.xelta-prod-use1.k3s.internal:6380  replica
        + a Sentinel on :26379 in each region (2 of 3 must agree to fail over)
```

- Each node runs on its region's k3s server with the host network, replicating over VPC peering.
- Apps never connect to a node. They use HAProxy (`valkey.platform:6379`, NodePort 30379), which
  checks all three nodes and forwards to the one reporting `role:master`.
- From Paris and Ohio every Redis call crosses to Mumbai (about +115 / +200 ms).
  Sessions, queues and job state are shared by all regions.
- **Failover:** if Mumbai's node is down for 15 s, the Sentinels promote Paris (then Ohio).
  HAProxy in every region follows within a few seconds; replication is asynchronous, so the last
  writes before the failure can be lost. Mumbai rejoins as a replica when it returns.
- **Fail back to Mumbai** once it has caught up (it has the lowest replica priority, so it wins):
  ```sh
  # on any k3s server (aws ssm start-session ...)
  PW=$(k3s kubectl -n platform get secret valkey-auth -o jsonpath='{.data.password}' | base64 -d)
  k3s kubectl -n platform exec valkey-0 -c sentinel -- valkey-cli -p 26379 -a "$PW" SENTINEL FAILOVER xelta
  ```
- **Status:** `... -c sentinel -- valkey-cli -p 26379 -a "$PW" SENTINEL MASTER xelta`, or
  `... -c valkey -- valkey-cli -p 6380 -a "$PW" INFO replication`.
- The password is shared: SSM `/xelta/<env>/valkey/password` (ap-south-1), copied to every
  region's Secret `platform/valkey-auth` by `env-sync`.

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
1. Actions → `build-image` → service (or `all-k3s`), ref empty = its prod branch from
   `k8s/services.tsv`. The image is pushed to every region's ECR, tagged with the 12-char
   commit; the run summary shows the tag.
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
`scripts/argocd-ui.sh <region>` does the steps below: prints the admin password and opens http://localhost:8080.

```sh
IID=<k3s server instance id>; IP=<its private IP>
aws ssm start-session --region <region> --target "$IID" \
  --document-name AWS-StartPortForwardingSessionToRemoteHost \
  --parameters "host=$IP,portNumber=30090,localPortNumber=8080"
# open http://localhost:8080 - user admin, password:
#   k3s kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
```

## Secrets / runtime config

Values never go through git or Terraform. The **Mumbai env bucket** holds every app's env,
and **Actions → `env-sync`** (environment, region = all) writes each region's copy and
restarts the services:

| Service | Edit (Mumbai) | Each region gets |
|---|---|---|
| frontend | `s3://xelta-<env>-aps1-env-<account>/frontend.env` (or GitHub secret `FRONTEND_ENV`) | `s3://<name>-env-<account>/frontend.env` |
| backend | `s3://xelta-<env>-aps1-env-<account>/backend.env` (or GitHub secret `BACKEND_ENV`) | `s3://<name>-env-<account>/backend.env` |
| k3s app | `s3://xelta-<env>-aps1-env-<account>/apps/<app>.env` | Secret `apps/<app>-env` |

```sh
aws s3 cp .env s3://xelta-prod-aps1-env-<account>/apps/dubbing.env --sse AES256 --region ap-south-1
```

`env-sync` keeps the app's values and sets the region-specific ones itself:
- **Valkey:** BE `REDIS_URL` / `NOTIF_REDIS_*` via `server.<name>.k3s.internal:30379`; k3s apps
  `REDIS_URL`, `REDIS_HOST`/`REDIS_IP`/`REDIS_PORT`/`REDIS_PASSWORD`/`REDIS_DB`, `CELERY_*`
  (their own DB) and `NOTIF_REDIS_*` (DB 7) via `valkey.platform:6379`. These always win.
- **`PMT_REDIS_*`** (payment queue) points at Valkey unless the BE env sets a different host;
  payment-xlt and worker-payment get the same queue.
- **`PAYMENT_SERVICE_ADDR`** = payment-xlt's gRPC (BE: `server.<name>.k3s.internal:30115`,
  k3s apps: `payment-xlt.apps:50051`).
- **`PROXY_SHARED_KEY`** (FE ↔ BE) and **`RATE_LIMIT_IP_SECRET`** are generated once per region
  and kept on re-runs.

The Valkey password is generated by `argocd-bootstrap` and stays in the cluster:

```sh
k3s kubectl -n platform get secret valkey-auth -o jsonpath='{.data.password}' | base64 -d
```

### Shared Secret for all k3s services (`apps/xelta-shared`)

Every k3s service also loads the Secret `xelta-shared` (namespace `apps`): the place for keys
the services share. It lives only in the clusters: `env-sync` creates it empty once and never
changes it, so set each key in **all three regions** (SSM shell on each region's k3s server):

```sh
# add or change one key (the value is read without echo, so it stays out of shell history)
K=OPENAI_API_KEY; read -rs -p "$K value: " V; echo
sudo k3s kubectl -n apps patch secret xelta-shared --type merge \
  -p "{\"data\":{\"$K\":\"$(printf %s "$V" | base64 -w0)\"}}"; unset V
# remove a key
sudo k3s kubectl -n apps patch secret xelta-shared --type json -p '[{"op":"remove","path":"/data/OPENAI_API_KEY"}]'
# list key names
sudo k3s kubectl -n apps get secret xelta-shared -o go-template='{{range $k, $v := .data}}{{$k}}{{"\n"}}{{end}}'
# pods read env at start: restart the services
sudo k3s kubectl -n apps rollout restart deploy
```

Precedence: the app's own Secret (`<app>-env`) wins over `xelta-shared`, so a key set there
never overrides the Valkey/notification/payment addresses `env-sync` sets per region.
Back up the values somewhere outside the clusters (e.g. a password manager): this Secret has
no copy elsewhere.

Optional GCP key file for xelta-view (not handled by `env-sync`):
`k3s kubectl -n apps create secret generic xelta-view-gcp --from-file=xelta-gcp.json`

## Turning a service off / on in an env

Argo CD deploys an app in an env only if `k8s/apps/<app>/values-<env>.yaml` exists.
- **Off:** rename it to `values-<env>.yaml.off` and merge. Argo CD deletes the app's
  resources in every region; its config (and pinned image tag) stays in git, and env-sync skips it.
- **On:** rename it back and merge (then run env-sync so its `<app>-env` Secret is current).

## Adding a service

1. A line in `k8s/services.tsv`, the name in `build-image`'s service list, and in
   `ecr.repositories` in the env's tfvars (apply). Build it.
2. `apps/<name>/values.yaml` (port, health path, resources, `redisDb`, `service.nodePort` if
   Kong routes to it) and `apps/<name>/values-<env>.yaml` (`image.tag`). Argo CD deploys it on merge.
3. Its env: `s3://xelta-<env>-aps1-env-<account>/apps/<name>.env`, then `env-sync`.
4. If public: a `gateway_routes` entry (`upstream = "k3s:<nodePort>"`) in the env's tfvars, then apply.
