"""Raise the k3s agent ASG by one when the utilisation alert fires (PRD s10).

Triggered through SNS by Alertmanager when server CPU or memory working set stays
above 70% for 5 minutes. Cluster Autoscaler covers pending pods; this covers load
that requests do not show. Idempotent and bounded by the ASG maximum.
"""
import json
import logging
import os

import boto3

logger = logging.getLogger()
logger.setLevel(logging.INFO)

ASG_NAME = os.environ["ASG_NAME"]
autoscaling = boto3.client("autoscaling")


def handler(event, _context):
    for record in event.get("Records", []):
        message = record.get("Sns", {}).get("Message", "")
        logger.info("alert received: %s", message[:500])
        if _is_resolved(message):
            logger.info("resolved notification ignored")
            return {"changed": False, "reason": "resolved"}

    group = autoscaling.describe_auto_scaling_groups(AutoScalingGroupNames=[ASG_NAME])[
        "AutoScalingGroups"
    ]
    if not group:
        raise RuntimeError(f"ASG {ASG_NAME} not found")

    desired = group[0]["DesiredCapacity"]
    maximum = group[0]["MaxSize"]
    if desired >= maximum:
        logger.warning("ASG %s already at maximum %s", ASG_NAME, maximum)
        return {"changed": False, "reason": "at-maximum", "desired": desired}

    autoscaling.set_desired_capacity(
        AutoScalingGroupName=ASG_NAME, DesiredCapacity=desired + 1, HonorCooldown=True
    )
    logger.info("ASG %s desired %s -> %s", ASG_NAME, desired, desired + 1)
    return {"changed": True, "desired": desired + 1}


def _is_resolved(message: str) -> bool:
    try:
        body = json.loads(message)
    except ValueError:
        return False
    return isinstance(body, dict) and body.get("status") == "resolved"
