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

  validation {
    condition     = var.monthly_budget_usd > 0
    error_message = "monthly_budget_usd must be greater than 0."
  }
}

variable "alert_thresholds" {
  description = "Budget consumption percentages that trigger a notification"
  type        = list(number)
  default     = [50, 80, 100]

  validation {
    condition     = length(var.alert_thresholds) > 0 && alltrue([for t in var.alert_thresholds : t > 0 && t <= 1000])
    error_message = "alert_thresholds needs at least one value, each between 1 and 1000 (percent of the budget)."
  }

  validation {
    condition     = length(var.alert_thresholds) == length(distinct(var.alert_thresholds))
    error_message = "alert_thresholds must not repeat a value."
  }
}

variable "notification_emails" {
  description = "Email addresses subscribed to the budget alerts topic"
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for e in var.notification_emails : can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", e))])
    error_message = "Each notification_emails entry must be an email address."
  }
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

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "log_retention_days must be a value CloudWatch Logs accepts, for example 30, 90, or 365."
  }
}

variable "idle_report_reserved_concurrency" {
  description = "Reserved concurrency for the report Lambda. -1 leaves it unreserved. New AWS accounts often have a concurrency quota of 10, and AWS refuses any reservation that leaves fewer than 10 unreserved, so set 1 only if your quota is higher."
  type        = number
  default     = -1

  validation {
    condition     = var.idle_report_reserved_concurrency == -1 || var.idle_report_reserved_concurrency >= 1
    error_message = "idle_report_reserved_concurrency must be -1 (unreserved) or at least 1."
  }
}
