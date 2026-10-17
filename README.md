# Terraform AWS Cost Guardrails

**Problem it solves.** Cloud spend is the one bill that grows while nobody is
looking. A team ships a feature, forgets a NAT gateway, and finds out at the end
of the month when finance asks what happened. Without a budget threshold and a
notification path, there is no signal between "we deployed" and "we overspent".

**What this gives you.** A monthly AWS cost budget that publishes to an
encrypted SNS topic the moment spend crosses 50%, 80% or 100% of the limit, and
emails whoever you list. It is the cheapest possible guardrail: it provisions no
compute, and it is usually the first thing an organisation should apply to a new
AWS account.

## What it creates

| Resource | Purpose |
|---|---|
| `aws_budgets_budget.monthly` | Monthly COST budget with a configurable USD limit |
| `aws_sns_topic.budget_alerts` | KMS-encrypted topic AWS Budgets publishes to |
| `aws_sns_topic_policy.budget_alerts` | Lets `budgets.amazonaws.com` publish, scoped by `aws:SourceAccount` |
| `aws_sns_topic_subscription.email` | Email subscribers, one per address in `notification_emails` |
| `aws_kms_key.alerts` | Customer-managed key with rotation enabled, explicit key policy |

Thresholds are generated from the `alert_thresholds` list, so adding `25` or
`90` needs no code change.

## Requirements

| Tool | Version | Needed for |
|---|---|---|
| Terraform | >= 1.5.0 | Everything |
| AWS credentials | — | `terraform plan` / `apply` with permission to manage Budgets, SNS and KMS |

There is nothing to install beyond Terraform itself — the configuration uses the
AWS provider and no external modules.

## How to run it

```bash
# 1. Enter the project
cd terraform-aws-cost-guardrails

# 2. Download the provider
terraform init

# 3. Create your variable file from the example and edit it
cp terraform.tfvars.example terraform.tfvars
#    set monthly_budget_usd, and put your real address in notification_emails

# 4. See what will be created
terraform plan

# 5. Create it
terraform apply
```

> **Important:** the addresses in `notification_emails` receive an AWS
> confirmation email. Each one must click "Confirm subscription" before any alert
> is delivered — until then the topic has a subscriber that is not yet active.

### Verify

```bash
# The budget name and topic ARN
terraform output

# Confirm the budget exists (requires the AWS CLI)
aws budgets describe-budgets --account-id "$(aws sts get-caller-identity --query Account --output text)"
```

AWS Budgets evaluates cost data on its own schedule, so the first evaluation can
take up to a day to appear.

### Tear down

```bash
terraform destroy
```

## Configuration

| Variable | Type | Default | Description |
|---|---|---|---|
| `aws_region` | `string` | `us-east-1` | Region to deploy the guardrails into |
| `project_name` | `string` | `cost-guardrails` | Used for naming and tagging |
| `environment` | `string` | `prod` | Used for naming and tagging |
| `monthly_budget_usd` | `number` | `500` | Monthly budget limit in USD |
| `alert_thresholds` | `list(number)` | `[50, 80, 100]` | Percentages that trigger a notification |
| `notification_emails` | `list(string)` | `[]` | Email addresses to subscribe |
| `tags` | `map(string)` | `{}` | Extra tags on every resource |

## Testing and CI

Every push and pull request runs two jobs:

```bash
terraform fmt -check -recursive          # formatting gate
terraform init -backend=false            # no credentials needed
terraform validate                       # configuration gate
checkov -d . --framework terraform --compact --quiet   # static security scan
```

The configuration passes Checkov with zero failures. Findings that do not apply
are listed with a written justification in [`.checkov.yaml`](.checkov.yaml)
rather than silently ignored.

You can run exactly the same checks locally — all three commands above work
without AWS credentials.

## Project structure

```
terraform-aws-cost-guardrails/
├── versions.tf              # required_version + AWS provider pin
├── variables.tf             # every input with a description and type
├── main.tf                  # budget, topic, key, subscriptions
├── outputs.tf               # budget name, topic ARN, key ARN
├── terraform.tfvars.example # copy to terraform.tfvars and edit
├── .checkov.yaml            # reviewed, justified scan skips
├── .github/workflows/terraform.yml
└── LICENSE
```

## Notes and limitations

- Budget evaluation is **approximately** real time, not instantaneous. It is a
  guardrail, not a hard cap — AWS Budgets cannot stop spend. For that, add a
  budget *action* (for example an IAM deny policy) on top.
- One budget per deployment; run the project once per account you want covered.

## License

MIT — see [LICENSE](LICENSE).
