# Runbook: Add or remove a region (PRD s19 "Independent deploy and destroy")

A regional tree depends only on `global` and its own layers.

## Remove a region

1. Drain it: disable its pool in the Cloudflare dashboard and wait for traffic to reach zero.
2. Remove it from `scripts/render-roots.py` (`REGIONS` and the `prod` entry) and from `live/prod/connectivity` (peerings and zones). Pull request, review, apply `connectivity` and `cloudflare` first.
3. Destroy the region's layers in reverse order: `observability`, `k3s-bootstrap`, `ecs`, `k3s`, `network`. Data nodes, backup buckets and state buckets carry `prevent_destroy` and are removed deliberately by their owners.
4. Delete the region's entries from `global/ecr` replication and remove its state bucket last.

## Add a region

1. Pick CIDRs that do not overlap (VPC, pod, service) and add the region to `REGIONS` in `scripts/render-roots.py`; run the script; commit the new roots.
2. Bootstrap its state bucket (`scripts/bootstrap-state.sh`), then apply `network`, update `connectivity` and `global/ecr` (new destination), then add the region's pool in Cloudflare by hand, then `k3s`, `ecs`, `k3s-bootstrap`, `observability`.
3. Add the new region's bootstrap overlay to the GitOps repository.
