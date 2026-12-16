# Terraform AWS Cost Guardrails

Cloud spend is the one bill that grows while nobody is looking. A team ships a
feature, forgets a volume or an Elastic IP, and finds out at the end of the
month. This project adds two cheap signals to any AWS account:

1. **Budget alerts.** A monthly AWS cost budget emails you when spend crosses
   50%, 80%, and 100% of the limit.
2. **A daily idle-resource report.** A small Python Lambda lists resources that
   cost money while doing nothing: unattached EBS volumes, stopped instances,
   and unassociated Elastic IPs.

Both send to one KMS-encrypted SNS topic. Nothing here deletes or changes your
resources; it only tells you.

![Animated architecture diagram: AWS Cost Guardrails](docs/images/architecture.svg)

## Architecture

```mermaid
flowchart LR
    subgraph AWS["Your AWS account"]
        budget["AWS Budgets<br/>monthly cost budget<br/>50% · 80% · 100%"]
        sched["EventBridge rule<br/>daily, 13:00 UTC"]
        lambda["Lambda: idle report<br/>Python 3.13, read-only"]
        ec2api["EC2 APIs<br/>DescribeVolumes<br/>DescribeInstances<br/>DescribeAddresses"]
        topic["SNS topic<br/>encrypted with KMS"]
        kms["KMS key<br/>rotation on"]
        logs["CloudWatch Logs<br/>365 days, KMS"]
        alarm["CloudWatch alarm<br/>Lambda Errors > 0"]
    end
    email["Email subscribers"]
    slack["Slack channel<br/>(optional)"]

    budget -- "threshold crossed" --> topic
    sched -- "invoke" --> lambda
    lambda -- "list idle resources" --> ec2api
    lambda -- "publish report" --> topic
    lambda -. "optional webhook" .-> slack
    lambda --> logs
    alarm -- "report failed" --> topic
    kms -. "encrypts" .- topic
    kms -. "encrypts" .- logs
    topic --> email
```

What happens each day:

```mermaid
sequenceDiagram
    participant EB as EventBridge
    participant L as Lambda
    participant EC2 as EC2 API
    participant SNS as SNS topic
    participant You as Your inbox
    EB->>L: Scheduled event (13:00 UTC)
    L->>EC2: Describe volumes, instances, addresses
    EC2-->>L: Inventory
    L->>L: Build report (unattached, stopped, unassociated)
    alt Something idle, or notify_when_empty = true
        L->>SNS: Publish report
        SNS->>You: Email
    else Nothing idle
        L->>L: Log "Nothing to clean up" and stop
    end
```

## What it creates

| Resource | Purpose |
|---|---|
| `aws_budgets_budget.monthly` | Monthly COST budget with a configurable USD limit |
| `aws_sns_topic.budget_alerts` | KMS-encrypted topic for budget alerts, the daily report, and the failure alarm |
| `aws_sns_topic_policy.budget_alerts` | Lets AWS Budgets and CloudWatch publish, scoped by `aws:SourceAccount` |
| `aws_sns_topic_subscription.email` | One email subscription per address in `notification_emails` |
| `aws_kms_key.alerts` | Customer-managed key with rotation and an explicit key policy |
| `aws_lambda_function.idle_report` | Python function that builds the idle-resource report |
| `aws_iam_role.idle_report` | Least-privilege role: three EC2 Describe calls, publish to one topic, write its own logs |
| `aws_cloudwatch_event_rule.idle_report` | Daily schedule |
| `aws_cloudwatch_log_group.idle_report` | Function logs, 365-day retention, KMS-encrypted |
| `aws_cloudwatch_metric_alarm.idle_report_errors` | Notifies the topic if the report fails |

Set `enable_idle_report = false` to deploy only the budget alerts.

## Step-by-step guide

### 1. Get the tools

| Tool | Version | Check with |
|---|---|---|
| Terraform | 1.5 or newer | `terraform version` |
| AWS CLI | v2 | `aws --version` |
| Git | any recent | `git --version` |
| Python | 3.12 or newer (only for the tests) | `python3 --version` |

### 2. Sign in to AWS

Use a profile that can manage Budgets, SNS, KMS, Lambda, IAM roles, EventBridge,
and CloudWatch.

```bash
aws configure            # or: aws sso login --profile <your-profile>
aws sts get-caller-identity
```

The second command must print your account ID. If it fails, fix the sign-in
before you continue.

### 3. Get the code and set your values

```bash
git clone https://github.com/the-jodingo/terraform-aws-cost-guardrails.git
cd terraform-aws-cost-guardrails
cp terraform.tfvars.example terraform.tfvars
```

Open `terraform.tfvars` and set:

- `monthly_budget_usd`: for a personal lab account, start with `20`
- `notification_emails`: your real email address

`terraform.tfvars` is git-ignored, so your email never goes to GitHub.

### 4. Initialize Terraform

```bash
terraform init
```

This downloads the AWS and archive providers. The repository already has a
`.terraform.lock.hcl` (with hashes for Linux and macOS), so every run uses the same
provider versions.

### 5. Review the plan

```bash
terraform plan -out=tfplan
```

Read the plan. Expect 14 resources to add (with one email address) and 0 to change or destroy.

### 6. Apply

```bash
terraform apply tfplan
terraform output
```

### 7. Confirm your email subscription

AWS sends a "Subscription Confirmation" email to each address. Click
**Confirm subscription**. Until you do, no alert reaches you.

### 8. Test the daily report now

Create something idle on purpose: a 1 GiB unattached volume costs less than a
cent per day.

```bash
AZ=$(aws ec2 describe-availability-zones --query 'AvailabilityZones[0].ZoneName' --output text)
VOL=$(aws ec2 create-volume --availability-zone "$AZ" --size 1 --volume-type gp3 \
      --query VolumeId --output text)

aws lambda invoke \
  --function-name "$(terraform output -raw idle_report_function_name)" \
  --payload '{}' response.json
cat response.json
```

Expect `"unattached_volumes": 1` and `"notified": true`. Check your inbox for
"AWS idle resources: 1 found". Then delete the test volume:

```bash
aws ec2 delete-volume --volume-id "$VOL"
```

### 9. Check the budget

```bash
aws budgets describe-budgets \
  --account-id "$(aws sts get-caller-identity --query Account --output text)" \
  --query 'Budgets[].{Name:BudgetName,Limit:BudgetLimit.Amount}'
```

AWS Budgets evaluates cost data on its own schedule, so the first evaluation
can take up to a day.

### 10. Save proof for your portfolio

Put these screenshots in `docs/` and link them here:

- The budget in the AWS Billing console
- The confirmed SNS subscription
- The idle-report email from step 8
- The output of `make check`

### 11. Tear down

```bash
terraform destroy
```

The KMS key enters a 7-day deletion window and is then deleted.

## Run the tests locally

The Lambda has unit tests that run against [moto](https://github.com/getmoto/moto),
a fake AWS, so they need no account and cost nothing.

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
pytest -v tests
```

## Configuration

| Variable | Type | Default | Description |
|---|---|---|---|
| `aws_region` | `string` | `us-east-1` | Region to deploy into; the report covers this region |
| `project_name` | `string` | `cost-guardrails` | Used for naming and tagging |
| `environment` | `string` | `prod` | Used for naming and tagging |
| `monthly_budget_usd` | `number` | `500` | Monthly budget limit in USD |
| `alert_thresholds` | `list(number)` | `[50, 80, 100]` | Percentages that trigger a notification |
| `notification_emails` | `list(string)` | `[]` | Email addresses to subscribe |
| `enable_idle_report` | `bool` | `true` | Deploy the daily idle-resource report |
| `idle_report_schedule` | `string` | `cron(0 13 * * ? *)` | EventBridge schedule, UTC |
| `notify_when_empty` | `bool` | `false` | Send the report even when nothing is idle |
| `slack_webhook_url` | `string` (sensitive) | `""` | Optional Slack incoming webhook |
| `log_retention_days` | `number` | `365` | CloudWatch log retention for the report; must be a value CloudWatch accepts |
| `idle_report_reserved_concurrency` | `number` | `-1` | `-1` leaves the Lambda unreserved; see the design notes |
| `tags` | `map(string)` | `{}` | Extra tags on every resource |

## Checks before you push

Run every check with one command:

```bash
make check
```

| Target | What it runs |
|---|---|
| `make fmt` | `terraform fmt -check -recursive` |
| `make validate` | `terraform init -backend=false` and `terraform validate` |
| `make scan` | `checkov -d . --framework terraform` with the reviewed skips in [`.checkov.yaml`](.checkov.yaml) |
| `make lint` | `flake8` on the Lambda and tests, settings in [`.flake8`](.flake8) |
| `make test` | The Lambda unit tests with `pytest` against moto |

None of the checks need AWS credentials. Each Checkov skip has a written reason
in `.checkov.yaml` instead of an inline ignore.

## Cost

The KMS customer-managed key costs about $1 per month. At one run per day, the
Lambda, EventBridge, SNS email, and CloudWatch Logs usage are small enough to
round to cents for a personal account. Check
[AWS Budgets pricing](https://aws.amazon.com/aws-cost-management/aws-budgets/pricing/)
for the budget itself.

## Design notes

- **Read-only by design.** The Lambda role can call three EC2 `Describe` APIs
  and publish to one topic. It cannot stop, delete, or tag anything.
- **Service principals are scoped.** Budgets and CloudWatch may publish only
  when `aws:SourceAccount` is this account, which blocks confused-deputy use
  from other accounts.
- **The key policy names each service.** An encrypted SNS topic or log group
  fails silently if the service that writes to it cannot use the key, so the
  policy grants Budgets, CloudWatch alarms, and CloudWatch Logs exactly the
  KMS actions they need.
- **A guardrail, not a hard cap.** AWS Budgets cannot stop spend. To enforce a
  limit, add a budget action, for example an IAM deny policy.
- **Slack is best effort.** The report goes to SNS first. If the Slack webhook
  then fails, the error is logged and the run still succeeds, because a failed run
  is retried by Lambda and would send the same email again.
- **No reserved concurrency by default.** New AWS accounts often have a Lambda
  concurrency quota of 10, and AWS rejects any reservation that leaves fewer than
  10 unreserved. Set `idle_report_reserved_concurrency = 1` only if your quota is
  higher.
- **Inputs are validated.** A zero budget, repeated thresholds, a malformed
  email address, or a log retention CloudWatch does not support fails at
  `terraform plan`, not halfway through an apply.
- **One region per deployment.** The report covers the region you deploy to.
  Deploy once per region you use.

## License

MIT — see [LICENSE](LICENSE).
