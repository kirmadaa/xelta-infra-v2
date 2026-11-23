# Runbook: Fargate Spot capacity shortage (PRD scenario 7)

Every ECS service keeps one **on-demand** task (`FARGATE` base 1), so a Spot shortage never stops a service. The question is only whether the remaining tasks can carry load.

## What happens automatically

1. ECS cannot place Spot tasks and emits `SERVICE_TASK_PLACEMENT_FAILURE`.
2. The `xelta-<env>-<short>-spot-fallback` Lambda checks the service. If it runs below its desired count and uses Spot, it sets the capacity strategy to **on-demand only** and notifies the alert topic.
3. The service drifts from Terraform on purpose. The nightly drift job reports it until you restore the mix.

## What you do

1. Read the notification. Confirm in the console: ECS → cluster → service → Events.
2. Watch cost: on-demand tasks cost roughly 3x Spot per vCPU-hour; at these sizes that is small, but note the duration.
3. When Spot capacity is back (`aws ecs describe-services` shows no placement failures for an hour), restore the 20/80 mix by applying the region's `ecs` root:

```bash
cd live/prod/<region>/ecs && terraform init && terraform plan   # shows the strategy returning to FARGATE base 1 + FARGATE_SPOT weight 4
```

   Merge through the normal pull request path; do not apply by hand.

## k3s agents

Agents are Spot only. If they cannot launch (`aws autoscaling describe-scaling-activities`), the `price-capacity-optimized` allocation already tries other types and AZs. If agents are unavailable for long and the server is full, temporarily allow on-demand agents by changing the `k3s-agents` module's instances distribution through a pull request, then revert.

## Verification (AC-9)

In prep: stop every Fargate Spot task of a service (`aws ecs stop-task`). There must be zero failed requests, because the on-demand base task keeps serving.
