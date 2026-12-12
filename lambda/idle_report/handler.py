"""Daily idle-resource report for one AWS region.

Finds resources that cost money while doing nothing:

* EBS volumes that are not attached to any instance
* EC2 instances in the "stopped" state (their EBS volumes still bill)
* Elastic IP addresses that are not associated with anything

The summary goes to the SNS topic in TOPIC_ARN, and to Slack when
SLACK_WEBHOOK_URL is set. The function only reads inventory; it never
deletes or changes anything.
"""

import json
import logging
import os
import urllib.request

import boto3

logger = logging.getLogger()
logger.setLevel(logging.INFO)

SLACK_PREFIX = "https://hooks.slack.com/"
SNS_SUBJECT_LIMIT = 100


def find_unattached_volumes(ec2):
    """Return EBS volumes in the 'available' (unattached) state."""
    volumes = []
    paginator = ec2.get_paginator("describe_volumes")
    for page in paginator.paginate(Filters=[{"Name": "status", "Values": ["available"]}]):
        for volume in page["Volumes"]:
            volumes.append(
                {
                    "id": volume["VolumeId"],
                    "size_gib": volume["Size"],
                    "type": volume["VolumeType"],
                }
            )
    return volumes


def find_stopped_instances(ec2):
    """Return EC2 instances in the 'stopped' state."""
    instances = []
    paginator = ec2.get_paginator("describe_instances")
    filters = [{"Name": "instance-state-name", "Values": ["stopped"]}]
    for page in paginator.paginate(Filters=filters):
        for reservation in page["Reservations"]:
            for instance in reservation["Instances"]:
                name = next(
                    (tag["Value"] for tag in instance.get("Tags", []) if tag["Key"] == "Name"),
                    "",
                )
                instances.append(
                    {
                        "id": instance["InstanceId"],
                        "type": instance["InstanceType"],
                        "name": name,
                    }
                )
    return instances


def find_unassociated_eips(ec2):
    """Return Elastic IPs that are not associated with an instance or interface."""
    response = ec2.describe_addresses()
    return [
        {"ip": address.get("PublicIp", ""), "allocation_id": address.get("AllocationId", "")}
        for address in response["Addresses"]
        if "AssociationId" not in address
    ]


def build_report(region, volumes, instances, eips):
    """Return (total, text) for the three result lists."""
    total = len(volumes) + len(instances) + len(eips)
    lines = [f"Idle resource report for {region}: {total} item(s) found."]

    if volumes:
        lines += ["", f"Unattached EBS volumes ({len(volumes)}):"]
        lines += [f"  - {v['id']}  {v['size_gib']} GiB  {v['type']}" for v in volumes]

    if instances:
        lines += ["", f"Stopped EC2 instances ({len(instances)}):"]
        lines += [f"  - {i['id']}  {i['type']}  {i['name'] or '(no Name tag)'}" for i in instances]

    if eips:
        lines += ["", f"Unassociated Elastic IPs ({len(eips)}):"]
        lines += [f"  - {e['ip']}  {e['allocation_id']}" for e in eips]

    if total == 0:
        lines += ["", "Nothing to clean up."]
    else:
        lines += ["", "Review each item. Delete what you do not need; this report changes nothing."]

    return total, "\n".join(lines)


def post_to_slack(webhook_url, text):
    """Send text to a Slack incoming webhook. Returns the HTTP status."""
    if not webhook_url.startswith(SLACK_PREFIX):
        raise ValueError("SLACK_WEBHOOK_URL must start with " + SLACK_PREFIX)
    body = json.dumps({"text": text}).encode("utf-8")
    request = urllib.request.Request(
        webhook_url, data=body, headers={"Content-Type": "application/json"}, method="POST"
    )
    # nosec B310: the URL prefix is checked above.
    with urllib.request.urlopen(request, timeout=10) as response:  # nosec B310
        return response.status


def lambda_handler(event, context):
    region = os.environ.get("AWS_REGION", "us-east-1")
    topic_arn = os.environ["TOPIC_ARN"]
    notify_when_empty = os.environ.get("NOTIFY_WHEN_EMPTY", "false").lower() == "true"
    webhook_url = os.environ.get("SLACK_WEBHOOK_URL", "")

    ec2 = boto3.client("ec2", region_name=region)
    volumes = find_unattached_volumes(ec2)
    instances = find_stopped_instances(ec2)
    eips = find_unassociated_eips(ec2)

    total, report = build_report(region, volumes, instances, eips)
    logger.info(report)

    sent = False
    slack_sent = False
    if total > 0 or notify_when_empty:
        subject = f"AWS idle resources: {total} found in {region}"[:SNS_SUBJECT_LIMIT]
        boto3.client("sns", region_name=region).publish(
            TopicArn=topic_arn, Subject=subject, Message=report
        )
        sent = True
        if webhook_url:
            # The email has already gone out. If Slack fails, log it and finish:
            # raising here would make Lambda retry the whole run and send the
            # same email again.
            try:
                post_to_slack(webhook_url, report)
                slack_sent = True
            except Exception:  # noqa: BLE001 - any Slack failure is non-fatal
                logger.exception("Slack delivery failed; the SNS report was sent")

    return {
        "total": total,
        "unattached_volumes": len(volumes),
        "stopped_instances": len(instances),
        "unassociated_eips": len(eips),
        "notified": sent,
        "slack_notified": slack_sent,
    }
