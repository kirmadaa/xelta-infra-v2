# Context for agents: deploy frontend, backend and Kong to preprod

Self-contained brief. Build one deploy pipeline in each application repository that puts the real image into all three preprod regions. The infrastructure exists and runs placeholder images (nginx, stock Kong). Facts marked **CHECK** are not known to the infrastructure repository: read them from the application repository, do not guess.

## 1. Goal and scope

| Repository | Service | Container name | Port | New ECR repository (one in each region) |
| --- | --- | --- | --- | --- |
| `matchbest-group/app-xelta-frontend` | frontend | `frontend` | 3000 | `apps/preprod-app-xelta-frontend` |
| `matchbest-group/app-xelta` | backend | `backend` | 5000 | `apps/preprod-app-xelta` |
| `matchbest-group/xlt-kong` | kong | `kong` | 8000 (status 8100) | `platform/preprod-kong` |

Each repository already has `.github/workflows/deploy-dev-ecs.yml` for dev. Read it first and keep its build steps, build arguments and Dockerfile. Leave dev's workflow unchanged; add `.github/workflows/deploy-preprod-ecs.yml` and `scripts/deploy-preprod.sh`.

Rules:

- Open a pull request. A person merges it and starts the first run.
- GitHub OIDC only: no AWS access keys. Never print env files, passwords or task environment.
- Do not change AWS by hand, and do not run Terraform. Terraform ignores the task definition of these services, so a pipeline deploy is not reverted.
- Deploy only to clusters named `xelta-preprod-*`. The same roles can also reach dev.

## 2. What a person must do first

1. **Let the application repositories in.** Apply dev's IAM **from the branch `claude/vigilant-dijkstra-ccumfu`** of `kirmadaa/xelta-infra-v2`: Actions, `Deploy`, environment `dev`, action `apply`, region `global`, layer `global/iam`. The change is only on that branch; applying the same layer from `main` removes it again. To check, with dev-account credentials (must print `true`):

   ```bash
   aws iam get-role --role-name xelta-dev-global-iam-ecs-deploy --query 'contains(to_string(Role.AssumeRolePolicyDocument), `environment:preprod`)'
   ```

2. **In each application repository, create the GitHub environment `preprod`** with the *variable* (not secret) `AWS_ACCOUNT_ID` = the dev account number. Preprod lives in the dev account.
3. **Env files: already uploaded** (27 December 2026) for all three services and regions by the workflow `Preprod env files` on `main` of the infrastructure repository. It converts dev's files with `scripts/preprod-env-from-dev.py`. Run it again (action `upload`) after changing dev's settings or recreating preprod. Do not run `scripts/preprod.sh env`: it would overwrite these files. The pipelines can read the files but not write them.

## 3. AWS facts

| | Mumbai | Stockholm | Ohio |
| --- | --- | --- | --- |
| Region | `ap-south-1` | `eu-north-1` | `us-east-2` |
| Short name | `aps1` | `eun1` | `use2` |
| Cell code | `in` | `eu` | `us` |

- Cluster: `xelta-preprod-<short>-ecs`
- Service and task family: `xelta-preprod-<short>-ecs-<service>`
- Env file: `s3://xelta-preprod-<short>-ecs-env-<account>/services/<service>/.env`
- Logs: CloudWatch `/ecs/xelta-preprod-<short>-ecs-<service>` in that region
- Fargate Spot, Linux **x86_64**, 1 task per service and region (maximum 2). Frontend 0.25 vCPU / 512 MB, backend and Kong 0.5 vCPU / 1 GB.
- Each region has its own ECR repository, and its tasks pull only from it. Build once and push the same image to all three from GitHub (uploads are free); do not use ECR replication or cross-region pulls (both are billed).
- Public names: `https://app-test.xelta.ai` (frontend), `https://api-test.xelta.ai` (Kong, then backend).

Roles, both assumed through OIDC from a job that declares `environment: preprod`:

| Role | May | May not |
| --- | --- | --- |
| `xelta-dev-global-iam-ci-build` | create and push the repositories above in all three regions | push other repositories outside `ap-south-1` |
| `xelta-dev-global-iam-ecs-deploy` | describe and update services, register task definitions, read env files | run one-off tasks, read logs or Parameter Store, write env files |

**Use the `preprod-` repositories above, not dev's.** Dev's pipelines set a rule that keeps only the last two images. In a shared repository, two dev builds would delete the image preprod runs, and the next Spot restart could not pull it.

## 4. What the image must do

| Service | Container health check (inside the container) | Load balancer check |
| --- | --- | --- |
| frontend | `wget -qO- http://127.0.0.1:3000/api/health` | `GET /api/health` on 3000 returns 200 |
| backend | `wget -qO- http://127.0.0.1:5000/health` | none |
| kong | `kong health` | `GET /status` on 8100 returns 200 |

- `wget` must exist in the frontend and backend images (Alpine has it, Debian slim does not).
- Listen on `0.0.0.0`. Next.js standalone binds to `$HOSTNAME`: set `ENV HOSTNAME=0.0.0.0` in the Dockerfile.
- Health endpoints must answer within about 60 seconds of start, and should not depend on another region.
- Handle SIGTERM: Spot can stop a task at any time (60 seconds to finish).

## 5. Runtime configuration

All settings come from the env file, one per service and region, already filled with that region's own database and Redis. The pipeline attaches the file and never sets values itself.

- **Precedence:** the task definition's `environment` wins over the env file. Terraform sets some `KONG_*` values and `TRAEFIK_HOST` on Kong this way.
- **Backend:** its own region's PostgreSQL and Redis only. Reachable only from Kong in the same region, at `backend.ecs.preprod.<region>.platform.internal:5000`.
- **Frontend:** cannot reach the backend, a database or Redis privately. The browser calls the frontend's own address, and its server forwards to Kong at `https://api-test.xelta.ai`. Its env file has `NEXT_PUBLIC_API_BASE_URL=https://app-test.xelta.ai`, `API_BASE_URL` and `KONG_BASE_URL` = `https://api-test.xelta.ai`, and `NEXT_PUBLIC_XELTA_WS=wss://api-test.xelta.ai/ws`. **CHECK** which `NEXT_PUBLIC_*` values are baked in at build time and pass the same values as build arguments; dev's image cannot be reused then.
- **Kong:** must be the `xlt-kong` image, which carries the `xelta-session` plugin and renders its configuration from the environment. Its env file has `REDIS_URL` (all Redis settings derive from it), `APP_UPSTREAM_URL` (its region's backend), `XELTA_CELL_REGION`, `XELTA_CELL_PEERS`, `XELTA_CELL_SECRET`, `XELTA_GATEWAY_SECRET`, `SESSION_MODE=required` and `TRUST_CF_COUNTRY=true`. The image must support the cell variables: **CHECK** that the version being built does.
- There is no k3s in preprod: `TRAEFIK_HOST` does not resolve, and routes to k3s services fail. Kong must still start.
- Allowed origins and OAuth redirect URLs are already changed to the `-test` hostnames. **CHECK** the cookie domain, and that the new redirect URLs are registered with Google, Facebook, LinkedIn and Discord.
- **MongoDB and every other external service use dev's values.** Preprod therefore reads and writes dev's MongoDB. Only PostgreSQL and Redis are separate. Do not run destructive tests or migrations against MongoDB from preprod.

### How login and routing must behave

Tokens look like `xs_<cell>_<random>`. Kong reads the cell: its own is checked in local Redis and sent to the local backend; another cell's is forwarded to that region's Kong. At sign-up the home region comes from the country in `CF-IPCountry` (Europe `eu`, Americas `us`, the rest `in`). A login without a token asks the other two regions whether they know the email. If a region does not answer, Kong returns `503 CELL_UNAVAILABLE` and never guesses.

## 6. The deploy script

Save as `scripts/deploy-preprod.sh`, the same in all three repositories. It copies the running task definition and changes only what differs: the image, the env file, and the placeholder settings.

```bash
#!/usr/bin/env bash
# Roll one service in one preprod region to a new image.
# Needs: SERVICE (frontend|backend|kong), REGION, IMAGE (registry/repo@sha256:...)
set -euo pipefail
: "${SERVICE:?}" "${REGION:?}" "${IMAGE:?}"

case "$SERVICE" in frontend | backend | kong) ;; *) echo "unknown service $SERVICE" >&2; exit 1 ;; esac
case "$REGION" in
  ap-south-1) short=aps1 ;;
  eu-north-1) short=eun1 ;;
  us-east-2) short=use2 ;;
  *) echo "unknown region $REGION" >&2; exit 1 ;;
esac
[[ "$IMAGE" =~ @sha256:[a-f0-9]{64}$ ]] || { echo "IMAGE must be pinned by digest" >&2; exit 1; }
[[ "$IMAGE" == *".dkr.ecr.$REGION.amazonaws.com/"* ]] || { echo "IMAGE must come from the ECR of $REGION" >&2; exit 1; }

export AWS_DEFAULT_REGION="$REGION" AWS_PAGER=""
cluster="xelta-preprod-$short-ecs"
service="$cluster-$SERVICE"
account=$(aws sts get-caller-identity --query Account --output text)
bucket="xelta-preprod-$short-ecs-env-$account"
key="services/$SERVICE/.env"

aws s3api head-object --bucket "$bucket" --key "$key" >/dev/null ||
  { echo "cannot read s3://$bucket/$key: upload the env files first" >&2; exit 1; }

current=$(aws ecs describe-services --cluster "$cluster" --services "$service" \
  --query 'services[0].taskDefinition' --output text)
[ "$current" != "None" ] || { echo "service $service not found" >&2; exit 1; }

definition=$(aws ecs describe-task-definition --task-definition "$current" --query taskDefinition --output json |
  jq -c --arg name "$SERVICE" --arg image "$IMAGE" --arg env "arn:aws:s3:::$bucket/$key" '
    {family, taskRoleArn, executionRoleArn, networkMode, containerDefinitions, volumes,
     requiresCompatibilities, cpu, memory, runtimePlatform}
    # Real image and env file; drop the placeholder command.
    | .containerDefinitions |= map(if .name == $name
        then .image = $image | .environmentFiles = [{type: "s3", value: $env}] | del(.command)
        else . end)
    # The xlt-kong image renders its own config: drop the stock-Kong init container and settings.
    | if $name == "kong" then
        .volumes = []
        | .containerDefinitions |= map(select(.name == "kong")
            | del(.dependsOn) | .mountPoints = []
            | .environment |= map(select(.name | IN("KONG_DECLARATIVE_CONFIG", "KONG_PLUGINS", "KONG_ADMIN_LISTEN") | not)))
      else . end')

new=$(aws ecs register-task-definition --cli-input-json "$definition" \
  --query taskDefinition.taskDefinitionArn --output text)
echo "$REGION: ${current##*/} -> ${new##*/}"
aws ecs update-service --cluster "$cluster" --service "$service" --task-definition "$new" >/dev/null

stable=true
aws ecs wait services-stable --cluster "$cluster" --services "$service" || stable=false

# A failed deployment is rolled back by ECS and then also counts as stable,
# so check that the new revision is the one that runs.
running=$(aws ecs describe-services --cluster "$cluster" --services "$service" \
  --query "services[0].deployments[?status=='PRIMARY'].taskDefinition | [0]" --output text)
if [ "$stable" = false ] || [ "$running" != "$new" ]; then
  echo "$REGION: deploy failed, last events:" >&2
  aws ecs describe-services --cluster "$cluster" --services "$service" \
    --query 'services[0].events[:8].message' --output text | tr '\t' '\n' >&2
  exit 1
fi
echo "$REGION: $service runs ${new##*/}"
```

## 7. The workflow

`.github/workflows/deploy-preprod-ecs.yml`, shown for the backend. For the others change the two `env` values at the top, and take build arguments, context and Dockerfile from the repository's dev workflow.

```yaml
name: Deploy preprod

on:
  workflow_dispatch:

permissions:
  contents: read
  id-token: write

concurrency:
  group: deploy-preprod
  cancel-in-progress: false

env:
  SERVICE: backend
  ECR_REPOSITORY: apps/preprod-app-xelta
  REGIONS: ap-south-1 eu-north-1 us-east-2
  REGISTRY_ID: ${{ vars.AWS_ACCOUNT_ID }}

jobs:
  build:
    runs-on: ubuntu-latest
    environment: preprod
    outputs:
      digest: ${{ steps.build.outputs.digest }}
    steps:
      - uses: actions/checkout@v4

      - uses: aws-actions/configure-aws-credentials@v4
        with:
          role-to-assume: arn:aws:iam::${{ vars.AWS_ACCOUNT_ID }}:role/xelta-dev-global-iam-ci-build
          aws-region: ap-south-1

      - name: Create the image repositories on first use, and log in
        id: ecr
        run: |
          set -euo pipefail
          keep='{"rules":[{"rulePriority":1,"description":"Keep 5 images","selection":{"tagStatus":"any","countType":"imageCountMoreThan","countNumber":5},"action":{"type":"expire"}}]}'
          {
            echo "tags<<EOF"
            for region in $REGIONS; do
              registry="$REGISTRY_ID.dkr.ecr.$region.amazonaws.com"
              aws ecr describe-repositories --region "$region" --repository-names "$ECR_REPOSITORY" >/dev/null 2>&1 ||
                aws ecr create-repository --region "$region" --repository-name "$ECR_REPOSITORY" \
                  --image-tag-mutability IMMUTABLE --image-scanning-configuration scanOnPush=true >/dev/null
              aws ecr put-lifecycle-policy --region "$region" --repository-name "$ECR_REPOSITORY" \
                --lifecycle-policy-text "$keep" >/dev/null
              aws ecr get-login-password --region "$region" |
                docker login --username AWS --password-stdin "$registry" >/dev/null
              echo "$registry/$ECR_REPOSITORY:$GITHUB_SHA-$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
            done
            echo "EOF"
          } >> "$GITHUB_OUTPUT"

      - uses: docker/setup-buildx-action@v3

      - id: build
        uses: docker/build-push-action@v6
        with:
          context: .
          platforms: linux/amd64
          provenance: false
          push: true
          tags: ${{ steps.ecr.outputs.tags }} # one per region, same digest

  deploy:
    needs: build
    runs-on: ubuntu-latest
    environment: preprod
    timeout-minutes: 20
    strategy:
      max-parallel: 1 # a bad image stops at the first region
      matrix:
        region: [ap-south-1, eu-north-1, us-east-2]
    steps:
      - uses: actions/checkout@v4

      - uses: aws-actions/configure-aws-credentials@v4
        with:
          role-to-assume: arn:aws:iam::${{ vars.AWS_ACCOUNT_ID }}:role/xelta-dev-global-iam-ecs-deploy
          aws-region: ${{ matrix.region }}

      - run: bash scripts/deploy-preprod.sh
        env:
          REGION: ${{ matrix.region }}
          IMAGE: ${{ vars.AWS_ACCOUNT_ID }}.dkr.ecr.${{ matrix.region }}.amazonaws.com/${{ env.ECR_REPOSITORY }}@${{ needs.build.outputs.digest }}
```

- The **Run workflow** button appears only once the file is on the repository's default branch. After that any branch can be chosen.
- `AWS_ACCOUNT_ID` must be a variable. GitHub drops job outputs that contain a secret.
- If the repository calls a reusable workflow in `xlt-platform-workflows`, AWS still sees the calling repository; the jobs still need `environment: preprod`.

## 8. Database migrations

Each region has its own empty PostgreSQL (or the dump loaded into it), so a migration must run three times. The deploy role cannot run one-off tasks. **CHECK** how the backend migrates today, then either let the container migrate at start with a lock (two tasks can start together), or run migrations from the jump host (`docs/preprod.md`). Ask before adding permissions.

## 9. Order and acceptance

First deployment: **backend, then Kong, then frontend.** Later ones in any order.

- [ ] Each workflow is green in all three regions.
- [ ] `https://app-test.xelta.ai` shows the real application, and its API calls succeed.
- [ ] A protected API route returns 401 without a token.
- [ ] After sign-up, the token prefix matches the user's country, and the user exists only in that region's PostgreSQL.
- [ ] The same token works through the other two regions. With the Cloudflare Worker in place, force one with the header `x-test-region: in`, `eu` or `us`.
- [ ] After logout the token is refused in every region.

## 10. Troubleshooting

| Symptom | Cause |
| --- | --- |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | Section 2 step 1 not applied, the job lacks `environment: preprod` or `id-token: write`, or the repository is not in the trusted list. Names are case-sensitive. GitHub may send the subject with numeric IDs (`matchbest-group@<id>/<repo>@<id>`); that form is trusted today only for `xlt-kong` and `xlt-platform-workflows`. Compare with the subject in CloudTrail and ask for it to be added to `CI_GITHUB_REPOS` in `scripts/render-roots.py`. |
| `cannot read s3://...env` | Env files not uploaded: run the workflow `Preprod env files` with `upload`. |
| `ResourceInitializationError` in the service events | The env file is missing or malformed: one `KEY=value` per line, no quotes, no `export`. |
| `CannotPullContainerError` | The image is missing in that region's ECR, or was expired. |
| `not authorized to perform: ecr:...` in Stockholm or Ohio | Section 2 step 1 was applied before the per-region change. Apply it again from the branch. |
| `exec format error` | Image not built for `linux/amd64`. |
| Task starts, then "failed container health checks" | No `wget`, wrong port or path, or listening on `127.0.0.1` or `$HOSTNAME` only. |
| `unable to place a task` / capacity | No Spot capacity at the moment. Run again later. |
| Kong 503 for one region's users | That region's Kong or Redis is down, or `XELTA_CELL_SECRET` differs. |
