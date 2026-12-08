mock_provider "aws" {
  mock_data "aws_organizations_organization" {
    defaults = {
      id                = "o-abcdefghij"
      master_account_id = "111111111111"
      non_master_accounts = [
        { id = "222222222222" }, { id = "333333333333" }, { id = "444444444444" },
      ]
    }
  }
}

mock_provider "aws" {
  alias = "archive"
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::private-bedrock-mcp-audit-222222222222-eu-west-2" }
  }
}

variables {
  organization_id = "o-abcdefghij"
  account_ids = {
    management  = "111111111111"
    log_archive = "222222222222"
    security    = "333333333333"
    finance     = "444444444444"
  }
}

run "archive_and_billing" {
  command = plan

  assert {
    condition = (
      aws_cloudtrail.organization.is_organization_trail &&
      aws_cloudtrail.organization.is_multi_region_trail &&
      aws_cloudtrail.organization.enable_logging &&
      aws_cloudtrail.organization.enable_log_file_validation &&
      aws_s3_bucket_public_access_block.logs.block_public_policy &&
      aws_s3_bucket_versioning.logs.versioning_configuration[0].status == "Enabled"
    )
    error_message = "The organization requires a multi-region validated trail and private versioned archive."
  }

  assert {
    condition = (
      aws_iam_role_policy_attachment.billing_read.policy_arn == "arn:aws:iam::aws:policy/AWSBillingReadOnlyAccess" &&
      jsondecode(aws_iam_role.billing_read.assume_role_policy).Statement[0].Condition.ArnEquals["aws:PrincipalArn"] ==
      "arn:aws:iam::444444444444:role/PartnerFinanceReader"
    )
    error_message = "Only the dedicated finance role may assume the read-only billing role."
  }
}
