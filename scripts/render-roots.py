#!/usr/bin/env python3
"""Render the thin Terraform roots under live/ from scripts/templates/.

Every regional root is the same logic with different constants. Keeping the logic
in one template per layer stops the three production regions, prep and dev from
drifting apart. The rendered roots are committed (Terraform has to run from a real
directory) and CI runs `render-roots.py --check` to prove they match the templates.

Usage:
  scripts/render-roots.py            # write live/<env>/<region>/<layer>/*.tf
  scripts/render-roots.py --check    # exit 1 if any committed root differs

Template syntax: @@KEY@@ placeholders, and line-delimited conditionals
  # @@IF flag ... # @@ELSE ... # @@END      (flags: own_alb, shared_alb, ...)
"""
from __future__ import annotations

import argparse
import difflib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TEMPLATES = ROOT / "scripts" / "templates"

REGIONS = {
    "ap-south-1": dict(short="aps1", vpc="10.10.0.0/16", pod="10.110.0.0/16", svc="10.210.0.0/16"),
    "eu-north-1": dict(short="eun1", vpc="10.20.0.0/16", pod="10.120.0.0/16", svc="10.220.0.0/16"),
    "us-east-2": dict(short="use2", vpc="10.30.0.0/16", pod="10.130.0.0/16", svc="10.230.0.0/16"),
}

DEFAULT_STRATEGY = (
    '[\n    { capacity_provider = "FARGATE", base = 1, weight = 1 },\n'
    '    { capacity_provider = "FARGATE_SPOT", base = 0, weight = 4 },\n  ]'
)
SPOT_ONLY_STRATEGY = '[{ capacity_provider = "FARGATE_SPOT", base = 0, weight = 1 }]'

ENVS = {
    "prod": dict(
        regions=list(REGIONS),
        iam_env="prod", zone_env="prod", host_env="prod",
        host_prefix="", dns_prefix="", deletion_protection="true",
        min_tasks=2, desired_tasks=2, max_tasks=10,
        strategy=DEFAULT_STRATEGY, namespace_name="null",
        k3s_instance="r8g.xlarge",
        agent_types='["r8g.xlarge", "r7g.xlarge", "r6g.xlarge"]', agent_max=3, k3s_data_gb=100,
        rule_app=10, rule_api=20,
        layers=[
            ("network", "network", {"own_alb"}),
            ("ecs", "ecs", {"own_alb"}),
            ("k3s", "k3s", set()),
            ("k3s-bootstrap", "k3s-bootstrap", set()),
            ("observability", "observability", set()),
        ],
    ),
    "prep": dict(
        regions=["ap-south-1"],
        iam_env="prod", zone_env="prod", host_env="prod",
        host_prefix="prep.", dns_prefix="prep.", deletion_protection="false",
        min_tasks=1, desired_tasks=1, max_tasks=2,
        strategy=SPOT_ONLY_STRATEGY, namespace_name='"ecs.prep.ap-south-1.platform.internal"',
        k3s_instance="r8g.large",
        agent_types='["r8g.large", "r7g.large", "r6g.large"]', agent_max=1, k3s_data_gb=50,
        rule_app=110, rule_api=120,
        layers=[
            ("network", "network-shared", set()),
            ("ecs", "ecs", {"shared_alb"}),
            ("k3s", "k3s", {"redis"}),
            ("k3s-bootstrap", "k3s-bootstrap", {"redis"}),
        ],
    ),
    "dev": dict(
        regions=["ap-south-1"],
        iam_env="dev", zone_env="dev", host_env="dev",
        host_prefix="dev.", dns_prefix="", deletion_protection="false",
        min_tasks=1, desired_tasks=1, max_tasks=2,
        strategy=SPOT_ONLY_STRATEGY, namespace_name="null",
        k3s_instance="r8g.large",
        agent_types='["r8g.large", "r7g.large", "r6g.large"]', agent_max=1, k3s_data_gb=50,
        rule_app=10, rule_api=20,
        layers=[
            ("network", "network", {"own_alb"}),
            ("ecs", "ecs", {"own_alb", "bootstrap"}),
            ("k3s", "k3s", {"redis"}),
            ("k3s-bootstrap", "k3s-bootstrap", {"redis", "traefik443"}),
        ],
    ),
}

# Throwaway copy of the production request path: frontend, backend and Kong in all three
# regions, all on Spot, no k3s. It lives in dev's account, borrows dev's permission boundary
# and global state bucket, and is removed with the destroy workflow (docs/preprod.md).
ENVS["preprod"] = dict(
    regions=list(REGIONS),
    iam_env="dev", zone_env="preprod", host_env="preprod",
    host_prefix="preprod.", dns_prefix="", deletion_protection="false",
    min_tasks=1, desired_tasks=1, max_tasks=2,
    strategy=SPOT_ONLY_STRATEGY, namespace_name='"ecs.preprod.{region}.platform.internal"',
    rule_app=10, rule_api=20,
    layers=[
        ("network", "network", {"own_alb", "ephemeral", "cells"}),
        ("data", "data", set()),
        ("ecs", "ecs", {"own_alb", "ephemeral", "bootstrap", "cells"}),
    ],
)
# "cells": every region is a self-contained cell and Kong forwards requests to the Kong of
# the user's home region.
# "hosts_preprod": the account whose CI roles the application pipelines use for preprod.
GLOBAL_FLAGS = {"preprod": {"cells"}, "dev": {"hosts_preprod"}}
# Zone of the data node: t4g Spot capacity was missing in ap-south-1a.
DATA_SUBNET_INDEX = {"ap-south-1": 1}
PREPROD_NETS = {
    "ap-south-1": dict(vpc="10.50.0.0/16", pod="10.150.0.0/16", svc="10.250.0.0/16"),
    "eu-north-1": dict(vpc="10.60.0.0/16", pod="10.160.0.0/16", svc="10.251.0.0/16"),
    "us-east-2": dict(vpc="10.70.0.0/16", pod="10.170.0.0/16", svc="10.252.0.0/16"),
}

PREP_SUBNETS = dict(app=("10.10.64.0/24", "10.10.65.0/24"), k8s=("10.10.66.0/24", "10.10.67.0/24"))
PREP_POD, PREP_SVC = "10.111.0.0/16", "10.211.0.0/16"
DEV_VPC, DEV_POD, DEV_SVC = "10.40.0.0/16", "10.140.0.0/16", "10.240.0.0/16"


GLOBAL_ROOTS = [
    # (env, path under live/<env>/, template, default region, alias regions, extra providers)
    ("prod", "global/iam", "global-iam", "us-east-2", {}, False),
    ("prod", "global/security", "global-security", "us-east-2",
     {"aps1": "ap-south-1", "eun1": "eu-north-1", "use2": "us-east-2"}, False),
    ("prod", "global/ecr", "global-ecr", "us-east-2", {"aps1": "ap-south-1", "eun1": "eu-north-1"}, False),
    ("prod", "connectivity", "connectivity", "ap-south-1",
     {"aps1": "ap-south-1", "eun1": "eu-north-1", "use2": "us-east-2"}, False),
    ("preprod", "connectivity", "connectivity", "ap-south-1",
     {"aps1": "ap-south-1", "eun1": "eu-north-1", "use2": "us-east-2"}, False),
    ("preprod", "jump", "jump", "ap-south-1",
     {"aps1": "ap-south-1", "eun1": "eu-north-1", "use2": "us-east-2"}, False),
    ("dev", "global/iam", "global-iam", "us-east-2", {}, False),
    ("dev", "global/security", "global-security", "us-east-2",
     {"aps1": "ap-south-1", "eun1": "eu-north-1", "use2": "us-east-2"}, False),
]

STATE_BUCKETS = {
    "prod": ["global", "aps1", "eun1", "use2"],
    "prep": ["aps1"],
    "dev": ["global", "aps1"],
    "preprod": [],
}
# Environments whose state lives in another environment's bucket: (bucket, region).
SHARED_STATE = {"preprod": ("xelta-dev-global-tfstate", "us-east-2")}
GH_ENVIRONMENTS = {"prod": ["prod", "prep"], "dev": ["dev"], "preprod": []}
# Region of the registry the image pipelines push to: prod keeps the us-east-2 hub; dev pushes
# to its own region so ECS pulls stay in-region.
ECR_REGION = {"prod": "us-east-2", "dev": "ap-south-1", "preprod": "ap-south-1"}
# Application repositories whose pipelines deploy to ECS (OIDC trust in global/iam).
# Branch the Argo CD root Application tracks per environment (bootstrap/<region>/ in GITOPS_REPO_URL).
# ecr-credential-provider download for nodes whose AMI does not bake it (the kubelet cannot pull
# from private ECR without it). Prod/prep use the monthly node image that bakes it; dev runs plain AL2023.
ECR_CREDENTIAL_PROVIDER_URL = {
    "prod": None,
    "prep": None,
    "dev": "https://artifacts.k8s.io/binaries/cloud-provider-aws/v1.31.7/linux/arm64/ecr-credential-provider-linux-arm64",
}

GIT_REVISION = {"prod": "main", "prep": "main", "dev": "xelta-gitops"}

CI_GITHUB_REPOS = {
    "prod": [],
    "preprod": [],
    "dev": ["matchbest-group/app-xelta", "matchbest-group/app-xelta-frontend", "matchbest-group/xlt-kong", "matchbest-group/xlt-platform-workflows",
            # xlt-kong has GitHub's immutable OIDC subject on: owner@id/repo@id replaces owner/repo.
            "matchbest-group@236844258/xlt-kong@1459682774",
            # xlt-platform-workflows: same immutable subject format.
            "matchbest-group@236844258/xlt-platform-workflows@1382805357"],
}


def provider_block(alias: str | None, region: str, env: str, component: str) -> str:
    head = 'provider "aws" {\n' + (f'  alias  = "{alias}"\n' if alias else "") + f'  region = "{region}"\n'
    tags = (f'\n  default_tags {{\n    tags = {{\n      Project     = "xelta"\n      Environment = "{env}"\n'
            f'      Region      = "{region}"\n      Component   = "{component}"\n      Owner       = "platform"\n'
            f'      CostCenter  = "platform"\n      ManagedBy   = "terraform"\n      Repository  = "xelta-infra-v2"\n    }}\n  }}\n}}\n')
    return head + tags


def hcl_multiline(items: list[str]) -> str:
    return "[\n" + "".join(f'    "{i}",\n' for i in items) + "  ]"


def hcl_list(items: list[str]) -> str:
    return "[" + ", ".join(f'"{i}"' for i in items) + "]"


def values(env: str, region: str, layer: str, template: str) -> dict[str, str]:
    e, r = ENVS[env], REGIONS[region]
    vpc, pod, svc = r["vpc"], r["pod"], r["svc"]
    remote = [v["vpc"] for k, v in REGIONS.items() if k != region]
    if env == "prep":
        pod, svc = PREP_POD, PREP_SVC
    if env == "dev":
        vpc, pod, svc, remote = DEV_VPC, DEV_POD, DEV_SVC, []
    if env == "preprod":
        n = PREPROD_NETS[region]
        vpc, pod, svc = n["vpc"], n["pod"], n["svc"]
        remote = [v["vpc"] for k, v in PREPROD_NETS.items() if k != region]
    state_bucket, state_region = SHARED_STATE.get(env, (f"xelta-{env}-{r['short']}-tfstate", region))
    extra, extra_cfg = "", ""
    v = {
        "ENV": env, "REGION": region, "SHORT": r["short"], "LAYER": layer, "TEMPLATE": template,
        "STATE_BUCKET": state_bucket, "STATE_REGION": state_region,
        "VPC_CIDR": vpc, "POD_CIDR": pod, "SVC_CIDR": svc,
        "REMOTE_VPC_CIDRS": hcl_list(remote),
        "PEER_REGIONS": hcl_list([k for k in REGIONS if k != region]),
        "DATA_SUBNET_INDEX": str(DATA_SUBNET_INDEX.get(region, 0)),
        "CREATE_PRIVATE_DNS": "true" if env == "dev" else "false",
        "IAM_ENV": e["iam_env"], "ZONE_ENV": e["zone_env"], "HOST_ENV": e["host_env"],
        "HOST_PREFIX": e["host_prefix"], "DNS_PREFIX": e["dns_prefix"],
        "DELETION_PROTECTION": e["deletion_protection"],
        "MIN_TASKS": str(e["min_tasks"]), "DESIRED_TASKS": str(e["desired_tasks"]), "MAX_TASKS": str(e["max_tasks"]),
        "CAPACITY_STRATEGY": e["strategy"], "NAMESPACE_NAME": e["namespace_name"].format(region=region),
        "K3S_INSTANCE_TYPE": e.get("k3s_instance", ""), "AGENT_TYPES": e.get("agent_types", "[]"),
        "AGENT_MAX": str(e.get("agent_max", 0)), "K3S_DATA_GB": str(e.get("k3s_data_gb", 0)),
        "RULE_PRIORITY_APP": str(e["rule_app"]), "RULE_PRIORITY_API": str(e["rule_api"]),
        "IS_HUB": "true" if (env == "prod" and region == "ap-south-1") else "false",
        "APP_CIDR_0": PREP_SUBNETS["app"][0], "APP_CIDR_1": PREP_SUBNETS["app"][1],
        "K8S_CIDR_0": PREP_SUBNETS["k8s"][0], "K8S_CIDR_1": PREP_SUBNETS["k8s"][1],
        "EXTRA_PROVIDERS": extra, "EXTRA_PROVIDER_CONFIG": extra_cfg,
        "GIT_REVISION": GIT_REVISION.get(env, "main"),
        "ECR_PROVIDER_URL": "null" if ECR_CREDENTIAL_PROVIDER_URL.get(env) is None else '"' + ECR_CREDENTIAL_PROVIDER_URL[env] + '"',
    }
    return v


def apply_conditionals(text: str, flags: set[str]) -> str:
    out, stack = [], []  # stack of (active_before, flag_value, in_else)
    active = True
    for line in text.splitlines(keepends=True):
        m = re.match(r"\s*# @@(IF|ELSE|END)\b\s*(\w*)", line)
        if m:
            kind, flag = m.groups()
            if kind == "IF":
                stack.append((active, flag in flags))
                active = active and (flag in flags)
            elif kind == "ELSE":
                before, value = stack[-1]
                active = before and not value
            else:
                active, _ = stack.pop()
            continue
        if active:
            out.append(line)
    if stack:
        raise SystemExit("unterminated @@IF block")
    return "".join(out)


def substitute(text: str, vals: dict[str, str]) -> str:
    def repl(m: re.Match) -> str:
        key = m.group(1)
        if key not in vals:
            raise SystemExit(f"unknown placeholder @@{key}@@")
        return vals[key]

    return re.sub(r"@@([A-Z0-9_]+)@@", repl, text)


def render(env: str, region: str, layer: str, template: str, flags: set[str]) -> dict[str, str]:
    vals = values(env, region, layer, template)
    files = {}
    tf = (TEMPLATES / "_terraform.tf.tpl").read_text()
    files["terraform.tf"] = substitute(tf, vals)
    for name in ("main", "variables", "outputs"):
        p = TEMPLATES / template / f"{name}.tf.tpl"
        if p.exists() and p.read_text().strip():
            files[f"{name}.tf"] = substitute(apply_conditionals(p.read_text(), flags), vals)
    return files


def jump_blocks(env: str, aliases: dict[str, str]) -> dict[str, str]:
    """Per-region blocks of the jump layer: Terraform cannot loop over providers."""
    lookups, net, access = "", [], ""
    for a, region in aliases.items():
        lookups += f'''data "aws_ssm_parameter" "{a}" {{
  provider = aws.{a}
  for_each = toset(["vpc_id", "vpc_cidr"])
  name     = "/platform/tf/{env}/{region}/network/${{each.value}}"
}}

data "aws_security_group" "data_{a}" {{
  provider = aws.{a}
  vpc_id   = local.net.{a}.vpc_id

  tags = {{ Name = "xelta-{env}-{a}-sg-data" }}
}}

'''
        net.append(f'    {a} = {{ vpc_id = nonsensitive(data.aws_ssm_parameter.{a}["vpc_id"].value), '
                   f'cidr = nonsensitive(data.aws_ssm_parameter.{a}["vpc_cidr"].value) }}')
        access += f'''resource "aws_vpc_security_group_ingress_rule" "data_{a}" {{
  provider = aws.{a}
  for_each = {{ PostgreSQL = 5432, Valkey = 6379 }}

  security_group_id = data.aws_security_group.data_{a}.id
  description       = "${{each.key}} from the jump host"
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
  cidr_ipv4         = "${{module.jump_host.private_ip}}/32"
}}

resource "aws_ssm_association" "allow_postgres_{a}" {{
  provider = aws.{a}

  name             = "AWS-RunShellScript"
  association_name = "xelta-{env}-jump-allow-postgres"
  parameters       = {{ commands = local.allow_postgres }}

  # Fail the apply if the data node did not accept the change.
  wait_for_success_timeout_seconds = 600

  targets {{
    key    = "tag:NodeGroup"
    values = ["xelta-{env}-{a}-data"]
  }}
}}

'''
    return {"LOOKUPS": lookups.rstrip("\n") + "\n", "NET": "\n".join(net), "DATABASE_ACCESS": access.rstrip("\n")}


def render_global(env, path, template, default_region, aliases, cloudflare):
    component = path.split("/")[-1]
    buckets = [f"arn:aws:s3:::xelta-{env}-{b}-tfstate" for b in STATE_BUCKETS[env]]
    if env == "prod":
        buckets += [f"arn:aws:s3:::xelta-prep-{b}-tfstate" for b in STATE_BUCKETS["prep"]]
    providers = provider_block(None, default_region, env, component)
    for alias, region in aliases.items():
        providers += "\n" + provider_block(alias, region, env, component)
    extra = ""
    vals = {
        "ENV": env, "PATH": path, "TEMPLATE": template,
        "STATE_BUCKET": SHARED_STATE.get(env, (f"xelta-{env}-global-tfstate",))[0], "PROVIDERS": providers.rstrip("\n"),
        "EXTRA_PROVIDERS": extra,
        "GH_ENVIRONMENTS": hcl_list(GH_ENVIRONMENTS[env]),
        "CI_GITHUB_REPOS": hcl_list(CI_GITHUB_REPOS[env]),
        "STATE_BUCKET_ARNS": hcl_multiline(buckets),
        "ECR_REGION": ECR_REGION[env],
        "IAM_ENV": ENVS[env]["iam_env"] if env in ENVS else env,
        **(jump_blocks(env, aliases) if template == "jump" else {}),
    }
    files = {"terraform.tf": substitute((TEMPLATES / "_terraform-global.tf.tpl").read_text(), vals)}
    for name in ("main", "variables", "outputs"):
        p = TEMPLATES / template / f"{name}.tf.tpl"
        if p.exists() and p.read_text().strip():
            files[f"{name}.tf"] = substitute(apply_conditionals(p.read_text(), GLOBAL_FLAGS.get(env, set())), vals)
    return files


def targets():
    for env, cfg in ENVS.items():
        for region in cfg["regions"]:
            for layer, template, flags in cfg["layers"]:
                flags = set(flags)
                if layer == "k3s":
                    # One jump host per environment (prod's reaches all three regions over
                    # peering; prep and dev have their own).
                    if env == "dev" or env == "prep" or (env == "prod" and region == "ap-south-1"):
                        flags.add("jump_host")
                yield env, region, layer, template, flags


def terraform_fmt(path: Path) -> None:
    if shutil.which("terraform"):
        subprocess.run(["terraform", "fmt", "-recursive", str(path)], check=False,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true", help="fail if committed roots differ from the templates")
    ap.add_argument("--out", type=Path, default=ROOT / "live", help="output directory (default: live/)")
    args = ap.parse_args()

    out = Path(tempfile.mkdtemp()) if args.check else args.out
    for env, region, layer, template, flags in targets():
        d = out / env / region / layer
        d.mkdir(parents=True, exist_ok=True)
        for fname, content in render(env, region, layer, template, flags).items():
            (d / fname).write_text(re.sub(r"\n{3,}", "\n\n", content).rstrip("\n") + "\n")
    for env, path, template, region, aliases, cf in GLOBAL_ROOTS:
        d = out / env / path
        d.mkdir(parents=True, exist_ok=True)
        for fname, content in render_global(env, path, template, region, aliases, cf).items():
            (d / fname).write_text(re.sub(r"\n{3,}", "\n\n", content).rstrip("\n") + "\n")
    terraform_fmt(out)

    if not args.check:
        print(f"rendered into {out}")
        return 0

    bad = 0
    for env, region, layer, _t, _f in targets():
        for f in sorted((out / env / region / layer).glob("*.tf")):
            live = ROOT / "live" / env / region / layer / f.name
            want = f.read_text()
            have = live.read_text() if live.exists() else ""
            if want != have:
                bad += 1
                sys.stdout.writelines(difflib.unified_diff(
                    have.splitlines(True), want.splitlines(True), str(live), "rendered"))
    for env, path, *_ in GLOBAL_ROOTS:
        for f in sorted((out / env / path).glob("*.tf")):
            live = ROOT / "live" / env / path / f.name
            want = f.read_text()
            have = live.read_text() if live.exists() else ""
            if want != have:
                bad += 1
                sys.stdout.writelines(difflib.unified_diff(
                    have.splitlines(True), want.splitlines(True), str(live), "rendered"))
    shutil.rmtree(out, ignore_errors=True)
    if bad:
        print(f"\n{bad} file(s) differ. Run scripts/render-roots.py and commit the result.")
        return 1
    print("roots match templates")
    return 0


if __name__ == "__main__":
    sys.exit(main())
