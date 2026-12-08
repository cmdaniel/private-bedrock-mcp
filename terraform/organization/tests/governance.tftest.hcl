mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_organizations_organization" {
    defaults = {
      id                   = "o-abcdefghij"
      feature_set          = "ALL"
      enabled_policy_types = ["SERVICE_CONTROL_POLICY"]
      roots                = [{ id = "r-abcd" }]
    }
  }
}

variables {
  management_account_id = "111111111111"
  member_emails = {
    exp         = "exp@example.invalid"
    log_archive = "archive@example.invalid"
  }
}

run "ou_and_scp_layout" {
  command = plan

  assert {
    condition = (
      toset(keys(aws_organizations_organizational_unit.branch)) == toset(["workloads", "security", "finance"]) &&
      toset(keys(aws_organizations_organizational_unit.workload)) == toset(["exp", "preprod", "prod"]) &&
      toset(keys(aws_organizations_policy_attachment.ou)) == toset(["workloads", "security", "finance"]) &&
      toset(keys(aws_organizations_account.member)) == toset(["exp", "log_archive"])
    )
    error_message = "The three environments inherit the workload guardrails; audit and finance have separate OUs."
  }

  assert {
    condition     = alltrue([for policy in aws_organizations_policy.ou : length(policy.content) <= 5120])
    error_message = "SCP content must fit AWS Organizations' policy size limit."
  }
}
