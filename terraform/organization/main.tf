provider "aws" {
  region              = var.region
  allowed_account_ids = [var.management_account_id]
}

resource "aws_organizations_organization" "new" {
  count                = var.create_organization ? 1 : 0
  feature_set          = "ALL"
  enabled_policy_types = ["SERVICE_CONTROL_POLICY"]

  lifecycle {
    prevent_destroy = true
  }
}

data "aws_organizations_organization" "existing" {
  count = var.create_organization ? 0 : 1

  lifecycle {
    postcondition {
      condition     = self.feature_set == "ALL" && contains(self.enabled_policy_types, "SERVICE_CONTROL_POLICY")
      error_message = "The organization must have all features and SCPs enabled."
    }
  }
}

locals {
  org_id  = one(concat(aws_organizations_organization.new[*].id, data.aws_organizations_organization.existing[*].id))
  root_id = var.create_organization ? aws_organizations_organization.new[0].roots[0].id : data.aws_organizations_organization.existing[0].roots[0].id
  branches = {
    workloads = "Private Bedrock Workloads"
    security  = "Private Bedrock Security"
    finance   = "Private Bedrock Finance"
  }
  accounts = {
    exp         = { name = "Experiment", ou = aws_organizations_organizational_unit.workload["exp"].id }
    preprod     = { name = "Preproduction", ou = aws_organizations_organizational_unit.workload["preprod"].id }
    prod        = { name = "Production", ou = aws_organizations_organizational_unit.workload["prod"].id }
    log_archive = { name = "Log Archive", ou = aws_organizations_organizational_unit.branch["security"].id }
    security    = { name = "Security Audit", ou = aws_organizations_organizational_unit.branch["security"].id }
    finance     = { name = "FinOps", ou = aws_organizations_organizational_unit.branch["finance"].id }
  }
}

resource "aws_organizations_aws_service_access" "cloudtrail" {
  service_principal = "cloudtrail.amazonaws.com"
  depends_on        = [aws_organizations_organization.new]

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_organizations_organizational_unit" "branch" {
  for_each  = local.branches
  name      = each.value
  parent_id = local.root_id
}

resource "aws_organizations_organizational_unit" "workload" {
  for_each  = { exp = "Experiment", preprod = "Preproduction", prod = "Production" }
  name      = each.value
  parent_id = aws_organizations_organizational_unit.branch["workloads"].id
}

resource "aws_organizations_account" "member" {
  # Iteration uses only the non-sensitive static keys; emails are provisioner input.
  for_each  = { for key, account in local.accounts : key => account if contains(nonsensitive(keys(var.member_emails)), key) }
  name      = "Private Bedrock ${each.value.name}"
  email     = var.member_emails[each.key]
  parent_id = each.value.ou

  iam_user_access_to_billing = "DENY"
  role_name                  = "OrganizationAccountAccessRole"
  close_on_deletion          = false
  tags                       = { Project = "private-bedrock-mcp", AccountPurpose = each.key }

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [aws_organizations_policy_attachment.ou]
}

output "organization_id" {
  value = local.org_id
}

output "ou_ids" {
  value = merge(
    { for key, ou in aws_organizations_organizational_unit.branch : key => ou.id },
    { for key, ou in aws_organizations_organizational_unit.workload : key => ou.id }
  )
}

output "member_account_ids" {
  value = { for key, account in aws_organizations_account.member : key => account.id }
}
