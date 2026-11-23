"""Switch an ECS service from the Spot mix to on-demand Fargate (PRD s7).

ECS replaces an interrupted Spot task with another Spot task and never falls back
to on-demand by itself. When a service cannot place tasks because Fargate Spot
capacity is short, EventBridge delivers a SERVICE_TASK_PLACEMENT_FAILURE event and
this function rewrites that service's capacity provider strategy to FARGATE only,
keeping the existing on-demand base.

Reverting is deliberate: the next `terraform apply` restores the Spot mix, and the
nightly drift plan reports the difference in the meantime.
"""
import logging
import os

import boto3

logger = logging.getLogger()
logger.setLevel(logging.INFO)

CLUSTER = os.environ["CLUSTER_NAME"]
ALLOWED = set(os.environ["SERVICE_NAMES"].split(","))
TOPIC_ARN = os.environ["TOPIC_ARN"]

ecs = boto3.client("ecs")
sns = boto3.client("sns")


def handler(event, _context):
    detail = event.get("detail", {})
    resources = event.get("resources", [])
    service_arn = resources[0] if resources else ""
    service_name = service_arn.rsplit("/", 1)[-1]

    if service_name not in ALLOWED:
        logger.info("service %s is not managed here; ignoring", service_name)
        return {"changed": False, "reason": "not-allowed"}

    described = ecs.describe_services(cluster=CLUSTER, services=[service_name])
    services = described.get("services", [])
    if not services:
        return {"changed": False, "reason": "not-found"}

    service = services[0]
    strategy = service.get("capacityProviderStrategy", [])
    uses_spot = any(s["capacityProvider"] == "FARGATE_SPOT" for s in strategy)
    short_of_capacity = service["runningCount"] < service["desiredCount"]

    if not uses_spot:
        logger.info("%s already on-demand only", service_name)
        return {"changed": False, "reason": "already-on-demand"}
    if not short_of_capacity:
        logger.info("%s has all tasks running; no change", service_name)
        return {"changed": False, "reason": "healthy"}

    ecs.update_service(
        cluster=CLUSTER,
        service=service_name,
        capacityProviderStrategy=[{"capacityProvider": "FARGATE", "base": 1, "weight": 1}],
        forceNewDeployment=False,
    )
    message = (
        f"{service_name} in {CLUSTER} was switched to on-demand Fargate because Spot "
        f"capacity could not place tasks ({service['runningCount']}/{service['desiredCount']} "
        f"running; event {detail.get('eventName', 'unknown')}). Run terraform apply on the "
        "ecs layer once Spot capacity returns to restore the 20/80 mix."
    )
    sns.publish(TopicArn=TOPIC_ARN, Subject=f"Spot fallback: {service_name}", Message=message)
    logger.warning(message)
    return {"changed": True, "service": service_name}
