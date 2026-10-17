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
