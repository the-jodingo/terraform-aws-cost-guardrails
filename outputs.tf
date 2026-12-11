output "budget_name" {
  description = "Name of the monthly cost budget"
  value       = aws_budgets_budget.monthly.name
}

output "budget_alerts_topic_arn" {
  description = "ARN of the SNS topic that receives budget notifications"
  value       = aws_sns_topic.budget_alerts.arn
}

output "kms_key_arn" {
  description = "ARN of the KMS key encrypting the alert topic"
  value       = aws_kms_key.alerts.arn
}

output "idle_report_function_name" {
  description = "Name of the idle-resource report Lambda (empty when disabled)"
  value       = one(aws_lambda_function.idle_report[*].function_name)
}
