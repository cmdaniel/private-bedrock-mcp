# Terraform deployment runbook

Each directory below is a standalone Terraform root. Workload roots target distinct member accounts and use the same [workload module](modules/workload). The AWS provider verifies the target account before changing resources.

| Root | Credentials run as | Scope |
|---|---|---|
| [organization](organization) | Organizations management account | Organization or existing organization, dedicated OUs, SCPs, optional new accounts, CloudTrail trusted access |
| [audit](audit) | Management account, assuming an archive administration role for S3 | Multi-region organization trail, versioned and encrypted archive, cross-account audit and billing reader roles |
| [environments/exp](environments/exp) | Experiment workload deployment role | Synthetic experiments and first live smoke test |
| [environments/preprod](environments/preprod) | Separate preproduction workload deployment role | Repeat smoke tests and rehearse the promotion |
| [environments/prod](environments/prod) | Separate production workload deployment role | Production-shaped PoC cell with synthetic fixtures |

```mermaid
flowchart TD
    Org["AWS Organizations management<br/>Consolidated billing and organization trail"]
    W["Workloads OU<br/>Private network and role SCP"]
    S["Security OU<br/>Audit bucket and role SCP"]
    F["Finance OU<br/>Billing administration SCP"]
    Org --> W & S & F
    W --> Exp["Experiment OU"] --> EA["Experiment account"]
    W --> Pre["Preproduction OU"] --> PA["Preproduction account"]
    W --> Prod["Production OU"] --> PRA["Production account"]
    S --> Logs["Log archive account<br/>Private S3 archive"]
    S --> Sec["Security audit account<br/>Read-only audit principal"]
    F --> Fin["Finance account<br/>Read-only billing principal"]
    Org -->|"Organization CloudTrail"| Logs
    Sec -->|"Assume log reader"| Logs
    Fin -->|"Assume consolidated billing reader"| Org
```

## 1. Set up account boundaries

Use Terraform 1.10 or newer within version 1, the AWS CLI v2, distinct federated roles, and Session Manager Plugin on the client. Start in a dedicated sandbox account or OU tree, since the SCPs deliberately restrict network, IAM and SSM changes across every member beneath the workload branch. Have the AWS account owner complete the current [Bedrock model access prerequisites](https://docs.aws.amazon.com/bedrock/latest/userguide/model-access.html) for the selected Anthropic model. Run the workload with `model_backend=fixture` for a tunnel test before enabling Claude.

For Organizations, start with an all-features organization and SCPs enabled, or set `create_organization=true` in an eligible standalone management account. The following creates the dedicated OUs with no member accounts by default. Review the plan before applying it.

```bash
terraform -chdir=terraform/organization init
terraform -chdir=terraform/organization plan -var="management_account_id=$MANAGEMENT_ACCOUNT_ID"
terraform -chdir=terraform/organization apply -var="management_account_id=$MANAGEMENT_ACCOUNT_ID"
terraform -chdir=terraform/organization output -json
```

Set `member_emails` in a private variable file to vend individually approved accounts. The accepted keys are `exp`, `preprod`, `prod`, `log_archive`, `security`, and `finance`. New accounts are billable. With accounts that already exist in the same organization, move the intended accounts to the matching OUs using the organization administrator, or explicitly import those accounts into this root before managing their placement. Never use the same email or account for multiple stages. Import an already-managed Organizations CloudTrail trusted-access resource before reconciling it if needed. The audit root requires the account IDs and checks membership before writing the log archive.

### Core roles and SCPs

| Role | Location | Control |
|---|---|---|
| `OrganizationAccountAccessRole` or `PartnerFoundationAdmin` | Member account | Foundation team bootstraps reserved roles and handles break-glass. Narrow the trust policy to the management federation path and audit usage. |
| `PartnerDeployment` | Each workload account | Approved deployment pipeline provisions this workload. The workload SCP reserves sensitive network and SSM document changes for this role and foundation administrators. |
| `private-bedrock-mcp-{exp,preprod,prod}-runtime` | Corresponding workload account | Terraform creates the EC2 role. IAM plus the Bedrock endpoint policy permit one foundation model over the approved endpoint. |
| Dedicated tunnel user role | Workload account | Attach only the root’s emitted tunnel policy. It grants the fixed-port Session Manager document and the caller’s sessions on this instance. Case data requires an application token as well. |
| `PartnerSecurityReader` | Security audit account | Assign a federated identity with `sts:AssumeRole` only on the audit reader in the log archive account. The archive role reads the organization prefix. |
| `PartnerFinanceReader` | Finance account | Assign a federated identity with `sts:AssumeRole` only on the read-only billing role in management. Use linked-account filters in Cost Explorer to report per environment. |

IAM identity policies still grant every action. SCPs put a ceiling on member-account permissions and protect reserved roles from other member principals. The workload SCP applies to all three stage OUs by inheritance. The Organizations management account and service-linked roles are outside SCP enforcement, so secure those roles and inspect their events independently. The deny list is scoped to this architecture, and is not a general-purpose landing-zone perimeter. [AWS SCP semantics](https://docs.aws.amazon.com/organizations/latest/userguide/orgs_manage_policies_scps.html).

### Audit and billing

Once AWS Organizations has CloudTrail trusted access and the audit member accounts exist, assume the management role and run:

```bash
terraform -chdir=terraform/audit init
terraform -chdir=terraform/audit plan -var-file=/secure/path/audit.tfvars
terraform -chdir=terraform/audit apply -var-file=/secure/path/audit.tfvars
```

The variable file has `organization_id` and an `account_ids` object with `management`, `log_archive`, `security`, and `finance`. The archive provider assumes `OrganizationAccountAccessRole` by default. The audit root records AWS management events across the organization, including Session Manager activity and Bedrock Runtime Converse invocation metadata. It does not collect the application journal or model payloads. Protect the log bucket, application log access and retention according to your organization’s requirements. [AWS CloudTrail organization-trail prerequisites](https://docs.aws.amazon.com/awscloudtrail/latest/userguide/creating-an-organizational-trail-prepare.html), [Bedrock CloudTrail event types](https://docs.aws.amazon.com/bedrock/latest/userguide/logging-using-cloudtrail.html).

Activate the management account's IAM access to the Billing console where required. The Finance OU's trusted principal assumes the management read-only role for consolidated billing. Use the Organizations root's account IDs to map each linked account to its environment. Configure Cost Explorer and budgeting in the management account. [AWS Billing IAM access](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/control-access-billing.html).

### Terraform state

Keep separate state for all five roots. Local state is sufficient for a disposable sandbox. For shared AWS use, initialize each root with an independently authorized private S3 state key, versioning, encryption and `use_lockfile = true`. Supply the bucket and per-root key in a local backend configuration and add a partial `backend "s3" {}` declaration to each root. Do not point two roots at the same key. State can contain account bootstrap emails, generated credential digests and synthetic fixtures. Keep it outside Git and out of public artifacts.

## 2. Deploy and connect to the workload

From the repository root, use the dedicated environment's AWS profile or role. For exp, set `WORKLOAD_ACCOUNT_ID` to that account ID. Skip `init exp` if the demo credentials already exist and you intend to use them for the experiment. Generate separate credentials for each environment.

```bash
python3 scripts/demo.py init exp
terraform -chdir=terraform/environments/exp init
terraform -chdir=terraform/environments/exp plan \
  -var="account_id=$WORKLOAD_ACCOUNT_ID" \
  -var="model_backend=fixture" \
  -var-file=../../../.local/exp/terraform.tfvars.json
terraform -chdir=terraform/environments/exp apply \
  -var="account_id=$WORKLOAD_ACCOUNT_ID" \
  -var="model_backend=fixture" \
  -var-file=../../../.local/exp/terraform.tfvars.json
terraform -chdir=terraform/environments/exp output -json connection
```

Attach the emitted `tunnel_policy_arn` to a dedicated federated role. Switch to that role and use the emitted region, instance ID and document name.

```bash
aws ssm start-session --region "$MCP_REGION" --target "$MCP_INSTANCE_ID" \
  --document-name "$MCP_SESSION_DOCUMENT"
```

Keep the tunnel active and run `python3 scripts/demo.py smoke exp` in another terminal. Stop any local fixture server first. Repeat the plan and apply without the fixture override for Claude. An app artifact or token-digest change replaces the EC2 instance. Refresh the connection output, wait for the new instance to register with SSM, and open a new tunnel. The single completion call in the smoke command is billable with the Bedrock backend. EC2, EBS, CloudWatch detailed monitoring, and the three interface endpoints incur running charges even while the tunnel is closed. Use the experiment root for disposable demos and destroy its workload resources when finished.

## 3. Live acceptance checks

1. Verify the intended account IDs, all three OU/SCP attachments, and the membership of each workload, security and finance account.
2. Confirm the workload instance has no public address, no inbound security-group rule and no default route. Confirm all three endpoint DNS records resolve privately in the workload VPC.
3. With the dedicated tunnel role, confirm a standard shell session and a remote-host port-forwarding document are denied. Open the configured port-forwarding session and confirm it listens on workstation loopback.
4. Run the fixture smoke test, then the Bedrock smoke test. Both exercise allowed summaries, tool denial, same-tenant record denial, cross-tenant denial and the Code Mode interpreter. Close the tunnel and rerun the smoke command with `--expect-offline`.
5. Confirm the management trail delivers SSM and Bedrock invocation metadata to the correct organization prefix. With the security audit role, verify read access to that prefix and denial of writes. With the finance role, verify consolidated cost visibility and denial of billing mutation.
6. Before promoting, record the Git commit, account, selected AMI and model, tunnel checks and audit evidence. Use independent state, credentials and the next environment role to repeat the deployment.

No real AWS accounts or resources are created by the local and mock checks.
