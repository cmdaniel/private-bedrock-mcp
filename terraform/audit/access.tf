resource "aws_iam_role" "audit_read" {
  provider = aws.archive
  name     = "PartnerAuditLogReader"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::${var.account_ids.security}:root" }
      Action    = "sts:AssumeRole"
      Condition = { ArnEquals = { "aws:PrincipalArn" = "arn:aws:iam::${var.account_ids.security}:role/PartnerSecurityReader" } }
    }]
  })
}

resource "aws_iam_role_policy" "audit_read" {
  provider = aws.archive
  name     = "ReadOrganizationAuditLogs"
  role     = aws_iam_role.audit_read.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = "s3:ListBucket"
        Resource  = aws_s3_bucket.logs.arn
        Condition = { StringLike = { "s3:prefix" = ["${local.org_prefix}", "${local.org_prefix}/*"] } }
      },
      {
        Effect   = "Allow"
        Action   = "s3:GetObject"
        Resource = "${aws_s3_bucket.logs.arn}/${local.org_prefix}/*"
      },
    ]
  })
}

resource "aws_iam_role" "billing_read" {
  name = "PartnerOrganizationBillingReader"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::${var.account_ids.finance}:root" }
      Action    = "sts:AssumeRole"
      Condition = { ArnEquals = { "aws:PrincipalArn" = "arn:aws:iam::${var.account_ids.finance}:role/PartnerFinanceReader" } }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "billing_read" {
  role       = aws_iam_role.billing_read.name
  policy_arn = "arn:aws:iam::aws:policy/AWSBillingReadOnlyAccess"
}

output "organization_trail_arn" {
  value = aws_cloudtrail.organization.arn
}

output "archive_bucket" {
  value = aws_s3_bucket.logs.id
}

output "audit_reader_role_arn" {
  value = aws_iam_role.audit_read.arn
}

output "billing_reader_role_arn" {
  value = aws_iam_role.billing_read.arn
}
