#!/usr/bin/env python3
"""Generate modules/*/README.md from each module's variables.tf and outputs.tf.

  scripts/gen-module-docs.py           write the READMEs
  scripts/gen-module-docs.py --check   exit 1 if a README is out of date

Only the one-line purpose and the usage example are written by hand (below);
inputs and outputs always come from the code so they cannot drift (PRD AC-17).
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MODULES = ROOT / "modules"

PURPOSE = {
    "network": ("VPC with public, private-app, private-k8s and private-data tiers across three AZs, one NAT gateway, an S3 gateway endpoint, VPC flow logs and the Parameter Store contract that downstream layers read.", "PRD s15"),
    "security-groups": ("Security groups for the ALB, ECS services and k3s nodes, and the Cloudflare managed prefix list that locks the ALB to Cloudflare. Database groups belong to the data repository.", "PRD s15, s16"),
    "vpc-peering": ("One inter-region VPC peering connection with DNS resolution and routes on both sides. Needs two provider aliases, `aws.requester` and `aws.accepter`.", "PRD s6"),
    "private-dns": ("A private Route 53 zone `<region>.platform.internal`, associated with the other regions' VPCs, with optional records.", "PRD s15"),
    "kms": ("Four customer-managed keys per region (data, logs, secrets, state), account-level EBS encryption by default, and their ARNs published to Parameter Store.", "PRD s15"),
    "iam-baseline": ("GitHub OIDC provider, the permission boundary and the CI roles: Terraform plan (read-only), apply (writes confined by the boundary), image build and ECS deploy.", "PRD s15, s19, s24"),
    "iam-service-account-role": ("An IAM role assumable by exactly one Kubernetes service account through the cluster's self-hosted OIDC issuer.", "PRD s9"),
    "ecr": ("First-party and platform repositories (immutable tags, KMS, scan on push, lifecycle), cross-region replication from us-east-2, creation templates and pull-through caches in all three regions. Needs provider aliases `aws.aps1` and `aws.eun1`.", "PRD s14"),
    "ecs-cluster": ("ECS cluster with Fargate and Fargate Spot capacity providers, the Cloud Map private namespace and the per-region bucket for environment files.", "PRD s7"),
    "ecs-fargate-service": ("A Fargate service: task definition logging to CloudWatch Logs, per-service execution and task roles, the one-on-demand-then-20/80 Spot strategy, autoscaling and Cloud Map registration.", "PRD s7"),
    "kong": ("Kong OSS (DB-less) on Fargate with a config bucket and a baseline `kong.yml` that only answers `/healthz`. Developers own the configuration afterwards.", "PRD s8"),
    "ec2-single-node": ("An Auto Scaling group of exactly one instance with an encrypted persistent data volume and a fixed private IP, both re-acquired by user data on replacement.", "PRD s9, s19"),
    "data-node": ("One small on-demand instance running PostgreSQL and Valkey for throwaway environments (preprod): every region gets its own independent pair, with no replication. Production's data tier lives in the data repository.", "data contract"),
    "k3s-server": ("The k3s server: single-node ASG, hardened k3s configuration, hourly etcd snapshots to S3 and a self-hosted OIDC issuer for IRSA.", "PRD s9"),
    "k3s-agents": ("Spot-only agent ASG from zero, the Node Termination Handler queue and the Lambda that adds an agent when the utilisation alert fires.", "PRD s9, s10"),
    "k3s-bootstrap": ("Argo CD and the root Application delivered through Systems Manager, plus the IRSA roles for the platform add-ons.", "PRD s13, s19"),
    "secrets": ("Names and ARNs of the SecureString parameters (/platform/secret/<env>/<region>/<key>) that hold secrets. Terraform creates no parameter and never sees a value.", "PRD s15, s19"),
    "observability-infra": ("Loki and Tempo buckets, IRSA roles for the observability add-ons, the alert topic and the CloudWatch alarms that keep working when the k3s server is down.", "PRD s18"),
    "dr-automation": ("The Lambda that switches an ECS service to on-demand Fargate when Spot capacity cannot place tasks.", "PRD s7, s20"),
    "data-jump-host": ("One on-demand jump host with a public address and fixed private address that reaches the PostgreSQL and Valkey of every peered region, for loading and dumping test data in throwaway environments (preprod). SSH is closed unless a key and source addresses are given.", "data contract"),
    "jump-host": ("A private, Systems Manager-only instance for reaching the k3s API and nodes: no public address, no key pair, no inbound rule.", "PRD s15"),
    "security-baseline": ("Multi-region CloudTrail into an Object Lock archive bucket, GuardDuty and Security Hub in three regions with aggregation in ap-south-1, a cost-limited AWS Config and account guardrails. Needs provider aliases `aws.aps1`, `aws.eun1`, `aws.use2`.", "PRD s15, s25"),
    "shared-vpc-subnets": ("Private subnets, a route table to an existing NAT gateway and an S3 endpoint inside another environment's VPC (prep inside production's).", "PRD s6, s21"),
}


def blocks(text: str, kind: str):
    for m in re.finditer(rf'^{kind}\s+"([^"]+)"\s*\{{', text, re.M):
        depth, i = 1, m.end()
        while depth and i < len(text):
            depth += {"{": 1, "}": -1}.get(text[i], 0)
            i += 1
        yield m.group(1), text[m.end():i - 1]


def attr(body: str, name: str) -> str | None:
    m = re.search(rf'^\s*{name}\s*=\s*', body, re.M)
    if not m:
        return None
    i, depth, in_str = m.end(), 0, False
    start = i
    heredoc = body[i:i + 2] == "<<"
    if heredoc:
        return "(multi-line)"
    while i < len(body):
        c = body[i]
        if c == '"' and body[i - 1] != "\\":
            in_str = not in_str
        elif not in_str:
            if c in "{[(":
                depth += 1
            elif c in "}])":
                depth -= 1
            elif c == "\n" and depth <= 0:
                break
        i += 1
    return body[start:i].strip()


def one_line(s: str) -> str:
    return re.sub(r"\s+", " ", s).strip()


def esc(s: str) -> str:
    return s.replace("|", "\\|")


def render(module: Path) -> str:
    name = module.name
    purpose, ref = PURPOSE.get(name, ("Internal helper module.", ""))
    vars_text = (module / "variables.tf").read_text() if (module / "variables.tf").exists() else ""
    out_text = (module / "outputs.tf").read_text() if (module / "outputs.tf").exists() else ""
    lines = [f"# {name}", "", purpose + (f" ({ref})" if ref else ""), "",
             "<!-- generated by scripts/gen-module-docs.py; edit the module or the script, not this file -->", ""]
    lines += ["## Usage", "", "```hcl", f'module "{name.replace("-", "_")}" {{',
              f'  source = "../../../../modules/{name}"', "  # ... inputs below ...", "}", "```", ""]
    lines += ["## Inputs", "", "| Name | Description | Type | Default |", "| --- | --- | --- | --- |"]
    for vname, body in blocks(vars_text, "variable"):
        desc = (attr(body, "description") or "").strip('"')
        typ = one_line(attr(body, "type") or "any")
        default = attr(body, "default")
        shown = "**required**" if default is None else f"`{one_line(default)[:60]}`"
        lines.append(f"| `{vname}` | {esc(desc)} | `{esc(typ)}` | {esc(shown)} |")
    if not re.search(r'^variable ', vars_text, re.M):
        lines.append("| | none | | |")
    lines += ["", "## Outputs", "", "| Name | Description |", "| --- | --- |"]
    found = False
    for oname, body in blocks(out_text, "output"):
        found = True
        lines.append(f"| `{oname}` | {esc((attr(body, 'description') or '').strip(chr(34)))} |")
    if not found:
        lines.append("| | none |")
    lines += ["", "## Standards", "",
             "Tags carry the eight platform tags; every resource name follows `<org>-<env>-<region_short>-<component>-<qualifier>`; no secret values pass through variables or state.", ""]
    return "\n".join(lines)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args()
    stale = 0
    for module in sorted(p for p in MODULES.iterdir() if p.is_dir()):
        want = render(module)
        readme = module / "README.md"
        if args.check:
            if not readme.exists() or readme.read_text() != want:
                print(f"out of date: {readme.relative_to(ROOT)}")
                stale += 1
        else:
            readme.write_text(want)
    if args.check:
        return 1 if stale else 0
    print("module READMEs written")
    return 0


if __name__ == "__main__":
    sys.exit(main())
