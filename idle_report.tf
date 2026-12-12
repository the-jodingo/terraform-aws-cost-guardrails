# ---------------------------------------------------------------------------
# Daily idle-resource report
#
# A small Python Lambda runs once a day, finds resources that cost money while
# doing nothing (unattached EBS volumes, stopped instances, unassociated
# Elastic IPs) and publishes a summary to the same encrypted SNS topic as the
# budget alerts. Set enable_idle_report = false to skip all of it.
# ---------------------------------------------------------------------------

locals {
  idle_report_enabled = var.enable_idle_report
  idle_report_name    = "${local.name_prefix}-idle-report"
}

data "archive_file" "idle_report" {
  count = local.idle_report_enabled ? 1 : 0

  type        = "zip"
  source_dir  = "${path.module}/lambda/idle_report"
  output_path = "${path.module}/build/idle_report.zip"
  excludes    = ["__pycache__"]
}

# --- Logs ------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "idle_report" {
  count = local.idle_report_enabled ? 1 : 0

  name              = "/aws/lambda/${local.idle_report_name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.alerts.arn

  tags = local.common_tags
}

# --- IAM -------------------------------------------------------------------

data "aws_iam_policy_document" "idle_report_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "idle_report" {
  count = local.idle_report_enabled ? 1 : 0

  name               = local.idle_report_name
  assume_role_policy = data.aws_iam_policy_document.idle_report_assume.json

  tags = local.common_tags
}

data "aws_iam_policy_document" "idle_report" {
  count = local.idle_report_enabled ? 1 : 0

  # EC2 Describe calls do not support resource-level permissions, so "*" is required.
  statement {
    sid    = "ReadOnlyInventory"
    effect = "Allow"

    actions = [
      "ec2:DescribeVolumes",
      "ec2:DescribeInstances",
      "ec2:DescribeAddresses",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "PublishReport"
    effect    = "Allow"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.budget_alerts.arn]
  }

  statement {
    sid    = "UseAlertKey"
    effect = "Allow"

    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*",
    ]
    resources = [aws_kms_key.alerts.arn]
  }

  statement {
    sid    = "WriteOwnLogs"
    effect = "Allow"

    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
    ]
    resources = ["${aws_cloudwatch_log_group.idle_report[0].arn}:*"]
  }

  # X-Ray trace segments cannot be scoped to a resource.
  statement {
    sid    = "WriteTraces"
    effect = "Allow"

    actions = [
      "xray:PutTraceSegments",
      "xray:PutTelemetryRecords",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "idle_report" {
  count = local.idle_report_enabled ? 1 : 0

  name   = "idle-report"
  role   = aws_iam_role.idle_report[0].id
  policy = data.aws_iam_policy_document.idle_report[0].json
}

# --- Function --------------------------------------------------------------

resource "aws_lambda_function" "idle_report" {
  count = local.idle_report_enabled ? 1 : 0

  function_name    = local.idle_report_name
  description      = "Daily report of idle AWS resources in ${local.region}"
  role             = aws_iam_role.idle_report[0].arn
  runtime          = "python3.13"
  handler          = "handler.lambda_handler"
  filename         = data.archive_file.idle_report[0].output_path
  source_code_hash = data.archive_file.idle_report[0].output_base64sha256
  timeout          = 60
  memory_size      = 128

  # -1 by default: reserving even 1 fails on accounts whose concurrency quota
  # is 10. Runs are daily, so overlap is not a practical concern.
  reserved_concurrent_executions = var.idle_report_reserved_concurrency

  # Encrypts the environment variables, which can hold the Slack webhook URL.
  kms_key_arn = aws_kms_key.alerts.arn

  environment {
    variables = {
      TOPIC_ARN         = aws_sns_topic.budget_alerts.arn
      SLACK_WEBHOOK_URL = var.slack_webhook_url
      NOTIFY_WHEN_EMPTY = tostring(var.notify_when_empty)
    }
  }

  tracing_config {
    mode = "Active"
  }

  depends_on = [
    aws_cloudwatch_log_group.idle_report,
    aws_iam_role_policy.idle_report,
  ]

  tags = local.common_tags
}

# --- Schedule --------------------------------------------------------------

resource "aws_cloudwatch_event_rule" "idle_report" {
  count = local.idle_report_enabled ? 1 : 0

  name                = local.idle_report_name
  description         = "Runs the idle-resource report"
  schedule_expression = var.idle_report_schedule

  tags = local.common_tags
}

resource "aws_cloudwatch_event_target" "idle_report" {
  count = local.idle_report_enabled ? 1 : 0

  rule = aws_cloudwatch_event_rule.idle_report[0].name
  arn  = aws_lambda_function.idle_report[0].arn
}

resource "aws_lambda_permission" "idle_report" {
  count = local.idle_report_enabled ? 1 : 0

  statement_id  = "AllowEventBridgeInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.idle_report[0].function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.idle_report[0].arn
}

# --- Failure alarm ---------------------------------------------------------
# If the report itself fails, you hear about it on the same topic.

resource "aws_cloudwatch_metric_alarm" "idle_report_errors" {
  count = local.idle_report_enabled ? 1 : 0

  alarm_name          = "${local.idle_report_name}-errors"
  alarm_description   = "The idle-resource report Lambda returned an error"
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.budget_alerts.arn]

  dimensions = {
    FunctionName = aws_lambda_function.idle_report[0].function_name
  }

  tags = local.common_tags
}
