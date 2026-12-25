#!/usr/bin/env python3
"""List Terraform roots (directories under live/ with a terraform.tf) as JSON.

  changed-roots.py --all                 every root
  changed-roots.py --base origin/main    roots affected by the diff against a ref:
                                         roots whose own files changed, plus roots that
                                         use a changed module directly or through other modules
  changed-roots.py ... --env prod        restrict to one environment (prod, preprod, prep, dev)
  changed-roots.py ... --region eu-north-1   restrict to one region (global and connectivity roots are
                                         kept only when --region is "all" or "global")
  changed-roots.py ... --layer ecs       restrict to one layer (network, data, k3s, ecs, k3s-bootstrap,
                                         observability, global/iam, global/security, global/ecr,
                                         connectivity)

Output is sorted in apply order (global, network, connectivity, k3s/ecs, bootstrap,
observability) so a matrix with max-parallel 1 respects layer dependencies.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# Lower rank applies first. Layers with equal rank are independent of each other.
RANK = {
    "global/iam": 0, "global/security": 1, "network": 2, "global/ecr": 3, "connectivity": 4,
    "data": 5, "jump": 6, "k3s": 6, "ecs": 6, "k3s-bootstrap": 7, "observability": 8,
}
ENV_ORDER = {"dev": 0, "prep": 1, "preprod": 2, "prod": 3}


def all_roots() -> list[Path]:
    return sorted(p.parent.relative_to(ROOT) for p in (ROOT / "live").rglob("terraform.tf"))


def layer_of(root: Path) -> str:
    parts = root.parts  # live/<env>/<region>/<layer> | live/<env>/global/<layer> | live/<env>/connectivity
    if parts[2] == "global":
        return f"global/{parts[3]}"
    if parts[2] in ("connectivity", "jump"):
        return parts[2]
    return parts[3]


def sort_key(root: Path):
    return (ENV_ORDER[root.parts[1]], RANK.get(layer_of(root), 9), str(root))


def module_deps() -> dict[str, set[str]]:
    """module name -> modules it calls (by relative source path)."""
    deps: dict[str, set[str]] = {}
    for d in (ROOT / "modules").iterdir():
        if not d.is_dir():
            continue
        found: set[str] = set()
        for f in d.rglob("*.tf"):
            for m in re.finditer(r'source\s*=\s*"(\.\./[\w\-]+)"', f.read_text()):
                found.add(m.group(1)[3:])
        deps[d.name] = found
    return deps


def modules_used_by(root: Path) -> set[str]:
    used: set[str] = set()
    for f in (ROOT / root).glob("*.tf"):
        used.update(re.findall(r'modules/([\w\-]+)', f.read_text()))
    return used


def closure(mods: set[str], deps: dict[str, set[str]]) -> set[str]:
    out, todo = set(), list(mods)
    while todo:
        m = todo.pop()
        if m in out:
            continue
        out.add(m)
        todo.extend(deps.get(m, ()))
    return out


def changed_files(base: str) -> list[str]:
    res = subprocess.run(["git", "diff", "--name-only", f"{base}...HEAD"], cwd=ROOT,
                         capture_output=True, text=True, check=True)
    return [l for l in res.stdout.splitlines() if l]


def main() -> int:
    ap = argparse.ArgumentParser()
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--all", action="store_true")
    g.add_argument("--base")
    ap.add_argument("--env", choices=list(ENV_ORDER))
    ap.add_argument("--region", default="all")
    ap.add_argument("--layer", default="all")
    args = ap.parse_args()

    roots = all_roots()
    if args.base:
        files = changed_files(args.base)
        global_change = any(f.startswith(("scripts/templates/", "scripts/render-roots.py", ".terraform-version")) for f in files)
        changed_mods = {f.split("/")[1] for f in files if f.startswith("modules/") and f.count("/") > 1}
        deps = module_deps()
        picked = []
        for r in roots:
            own = any(f.startswith(str(r) + "/") for f in files)
            uses = bool(closure(modules_used_by(r), deps) & changed_mods) if changed_mods else False
            if global_change or own or uses:
                picked.append(r)
        roots = picked
    if args.env:
        roots = [r for r in roots if r.parts[1] == args.env]
    if args.region != "all":
        roots = [r for r in roots if r.parts[2] == args.region]
    if args.layer != "all":
        roots = [r for r in roots if layer_of(r) == args.layer]
    json.dump([str(r) for r in sorted(roots, key=sort_key)], sys.stdout)
    print()
    return 0


if __name__ == "__main__":
    sys.exit(main())
