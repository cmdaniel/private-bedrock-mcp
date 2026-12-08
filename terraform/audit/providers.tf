provider "aws" {
  region              = var.region
  allowed_account_ids = [var.account_ids.management]
}

provider "aws" {
  alias               = "archive"
  region              = var.region
  allowed_account_ids = [var.account_ids.log_archive]
  assume_role {
    role_arn = "arn:aws:iam::${var.account_ids.log_archive}:role/${var.log_archive_admin_role}"
  }
}

data "aws_organizations_organization" "current" {}

locals {
  name       = "private-bedrock-mcp-organization"
  trail_arn  = "arn:aws:cloudtrail:${var.region}:${var.account_ids.management}:trail/${local.name}"
  org_prefix = "AWSLogs/${var.organization_id}"
  member_ids = [for account in data.aws_organizations_organization.current.non_master_accounts : account.id]
}
