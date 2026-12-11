variable "aws_region" {
  description = "AWS region to deploy the guardrails into"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project name used for resource naming and tagging"
  type        = string
  default     = "cost-guardrails"
}

variable "environment" {
  description = "Deployment environment (for example dev, staging, prod)"
  type        = string
  default     = "prod"
}

variable "monthly_budget_usd" {
  description = "Monthly cost budget in US dollars that triggers the alerts"
  type        = number
  default     = 500
}

variable "alert_thresholds" {
  description = "Budget consumption percentages that trigger a notification"
  type        = list(number)
  default     = [50, 80, 100]
}

variable "notification_emails" {
  description = "Email addresses subscribed to the budget alerts topic"
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Additional tags applied to every resource created by this project"
  type        = map(string)
  default     = {}
}

# ---------------------------------------------------------------------------
# Idle-resource report
# ---------------------------------------------------------------------------

variable "enable_idle_report" {
  description = "Deploy the daily idle-resource report Lambda"
  type        = bool
  default     = true
}

variable "idle_report_schedule" {
  description = "EventBridge schedule for the report (UTC). The default runs at 13:00 UTC, 7:00 AM US Central."
  type        = string
  default     = "cron(0 13 * * ? *)"
}

variable "notify_when_empty" {
  description = "Send the report even when nothing idle is found"
  type        = bool
  default     = false
}

variable "slack_webhook_url" {
  description = "Optional Slack incoming-webhook URL. Leave empty to send the report by email only."
  type        = string
  default     = ""
  sensitive   = true

  validation {
    condition     = var.slack_webhook_url == "" || startswith(var.slack_webhook_url, "https://hooks.slack.com/")
    error_message = "slack_webhook_url must be empty or start with https://hooks.slack.com/."
  }
}

variable "log_retention_days" {
  description = "Days to keep the report's CloudWatch logs"
  type        = number
  default     = 365
}
