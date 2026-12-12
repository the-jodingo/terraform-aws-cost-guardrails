"""Unit tests for the idle-resource report, run against moto's fake AWS."""

import json
import os
import sys

import boto3
import pytest
from moto import mock_aws

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "lambda", "idle_report"))

import handler  # noqa: E402

REGION = "us-east-1"


@pytest.fixture(autouse=True)
def aws_env(monkeypatch):
    monkeypatch.setenv("AWS_ACCESS_KEY_ID", "testing")
    monkeypatch.setenv("AWS_SECRET_ACCESS_KEY", "testing")
    monkeypatch.setenv("AWS_SESSION_TOKEN", "testing")
    monkeypatch.setenv("AWS_DEFAULT_REGION", REGION)
    monkeypatch.setenv("AWS_REGION", REGION)
    monkeypatch.delenv("SLACK_WEBHOOK_URL", raising=False)
    monkeypatch.delenv("NOTIFY_WHEN_EMPTY", raising=False)


def _topic_with_queue():
    """Create an SNS topic with an SQS subscriber so tests can read what was published."""
    sns = boto3.client("sns", region_name=REGION)
    sqs = boto3.client("sqs", region_name=REGION)
    topic_arn = sns.create_topic(Name="alerts")["TopicArn"]
    queue_url = sqs.create_queue(QueueName="inbox")["QueueUrl"]
    queue_arn = sqs.get_queue_attributes(QueueUrl=queue_url, AttributeNames=["QueueArn"])[
        "Attributes"
    ]["QueueArn"]
    sns.subscribe(TopicArn=topic_arn, Protocol="sqs", Endpoint=queue_arn)
    return topic_arn, sqs, queue_url


def _messages(sqs, queue_url):
    response = sqs.receive_message(QueueUrl=queue_url, MaxNumberOfMessages=10)
    return [json.loads(m["Body"]) for m in response.get("Messages", [])]


@mock_aws
def test_reports_each_kind_of_idle_resource(monkeypatch):
    topic_arn, sqs, queue_url = _topic_with_queue()
    monkeypatch.setenv("TOPIC_ARN", topic_arn)

    ec2 = boto3.client("ec2", region_name=REGION)
    ec2.create_volume(AvailabilityZone=f"{REGION}a", Size=8, VolumeType="gp3")
    image_id = ec2.describe_images(Owners=["amazon"])["Images"][0]["ImageId"]
    instance_id = ec2.run_instances(
        ImageId=image_id,
        InstanceType="t3.micro",
        MinCount=1,
        MaxCount=1,
        TagSpecifications=[
            {"ResourceType": "instance", "Tags": [{"Key": "Name", "Value": "old-test-box"}]}
        ],
    )["Instances"][0]["InstanceId"]
    ec2.stop_instances(InstanceIds=[instance_id])
    ec2.allocate_address(Domain="vpc")

    result = handler.lambda_handler({}, None)

    assert result["unattached_volumes"] == 1
    assert result["stopped_instances"] == 1
    assert result["unassociated_eips"] == 1
    assert result["total"] == 3
    assert result["notified"] is True

    messages = _messages(sqs, queue_url)
    assert len(messages) == 1
    assert "3 found" in messages[0]["Subject"]
    assert "old-test-box" in messages[0]["Message"]


@mock_aws
def test_stays_quiet_when_nothing_is_idle(monkeypatch):
    topic_arn, sqs, queue_url = _topic_with_queue()
    monkeypatch.setenv("TOPIC_ARN", topic_arn)

    result = handler.lambda_handler({}, None)

    assert result["total"] == 0
    assert result["notified"] is False
    assert _messages(sqs, queue_url) == []


@mock_aws
def test_can_send_an_empty_report_on_request(monkeypatch):
    topic_arn, sqs, queue_url = _topic_with_queue()
    monkeypatch.setenv("TOPIC_ARN", topic_arn)
    monkeypatch.setenv("NOTIFY_WHEN_EMPTY", "true")

    result = handler.lambda_handler({}, None)

    assert result["notified"] is True
    assert "Nothing to clean up." in _messages(sqs, queue_url)[0]["Message"]


def test_rejects_a_webhook_that_is_not_slack():
    with pytest.raises(ValueError):
        handler.post_to_slack("https://example.com/hook", "hello")


def test_report_text_lists_items():
    total, text = handler.build_report(
        REGION,
        [{"id": "vol-1", "size_gib": 8, "type": "gp3"}],
        [],
        [{"ip": "203.0.113.10", "allocation_id": "eipalloc-1"}],
    )
    assert total == 2
    assert "vol-1" in text
    assert "203.0.113.10" in text


@mock_aws
def test_slack_failure_does_not_fail_the_run(monkeypatch):
    """A Slack outage must not raise, or Lambda's async retries resend the email."""
    topic_arn, sqs, queue_url = _topic_with_queue()
    monkeypatch.setenv("TOPIC_ARN", topic_arn)
    monkeypatch.setenv("NOTIFY_WHEN_EMPTY", "true")
    monkeypatch.setenv("SLACK_WEBHOOK_URL", "https://hooks.slack.com/services/T/B/X")

    def broken_slack(url, text):
        raise OSError("Slack is down")

    monkeypatch.setattr(handler, "post_to_slack", broken_slack)

    result = handler.lambda_handler({}, None)

    assert result["notified"] is True
    assert result["slack_notified"] is False
    assert len(_messages(sqs, queue_url)) == 1
