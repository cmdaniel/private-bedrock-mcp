data "aws_partition" "current" {}

locals {
  role           = "arn:${data.aws_partition.current.partition}:iam::*:role"
  bootstrap_role = "${local.role}/OrganizationAccountAccessRole"
  landing_admin  = "${local.role}/PartnerFoundationAdmin"
  deployment     = "${local.role}/PartnerDeployment"
  runtime_roles  = [for env in ["exp", "preprod", "prod"] : "${local.role}/private-bedrock-mcp-${env}-runtime"]
  workload_core  = [local.bootstrap_role, local.landing_admin, local.deployment]
  protected_roles = concat(local.workload_core, local.runtime_roles, [
    "${local.role}/PartnerSecurityReader", "${local.role}/PartnerFinanceReader",
    "${local.role}/PartnerAuditLogReader",
  ])
  scps = {
    workloads = [
      {
        Sid    = "DenyInternetGatewaysAndPublicAddressChanges"
        Effect = "Deny"
        Action = [
          "ec2:AttachInternetGateway", "ec2:CreateInternetGateway", "ec2:CreateNatGateway",
          "ec2:CreateEgressOnlyInternetGateway", "ec2:AllocateAddress", "ec2:AssociateAddress",
          "ec2:ModifySubnetAttribute",
        ]
        Resource = "*"
      },
      {
        Sid       = "DenyPublicIpv4AtLaunch"
        Effect    = "Deny"
        Action    = ["ec2:RunInstances", "ec2:CreateNetworkInterface"]
        Resource  = "arn:${data.aws_partition.current.partition}:ec2:*:*:network-interface/*"
        Condition = { Bool = { "ec2:AssociatePublicIpAddress" = "true" } }
      },
      {
        Sid    = "ReserveNetworkAndInstanceChangesForDeploymentRoles"
        Effect = "Deny"
        Action = [
          "ec2:RunInstances", "ec2:ModifyInstanceAttribute", "ec2:ModifyInstanceMetadataOptions",
          "ec2:CreateRoute", "ec2:ReplaceRoute", "ec2:AssociateRouteTable", "ec2:ReplaceRouteTableAssociation",
          "ec2:AuthorizeSecurityGroupIngress", "ec2:AuthorizeSecurityGroupEgress",
          "ec2:ModifySecurityGroupRules", "ec2:ModifyNetworkInterfaceAttribute",
          "ec2:AssociateIamInstanceProfile", "ec2:ReplaceIamInstanceProfileAssociation",
          "ec2:CreateVpcPeeringConnection", "ec2:AcceptVpcPeeringConnection",
          "ec2:CreateTransitGatewayVpcAttachment", "ec2:AttachVpnGateway",
          "ec2:CreateVpcEndpointServiceConfiguration",
          "ec2:CreateVpcEndpoint", "ec2:ModifyVpcEndpoint", "ec2:DeleteVpcEndpoints",
          "ssm:CreateDocument", "ssm:UpdateDocument", "ssm:UpdateDocumentDefaultVersion",
          "ssm:ModifyDocumentPermission",
        ]
        Resource  = "*"
        Condition = { ArnNotLike = { "aws:PrincipalArn" = local.workload_core } }
      },
      {
        Sid    = "DenySessionDocumentsOtherThanTheFixedPort"
        Effect = "Deny"
        Action = "ssm:StartSession"
        NotResource = [
          "arn:${data.aws_partition.current.partition}:ec2:*:*:instance/*",
          "arn:${data.aws_partition.current.partition}:ssm:*:*:document/private-bedrock-mcp-*-port",
        ]
        Condition = { ArnNotLike = { "aws:PrincipalArn" = [local.bootstrap_role, local.landing_admin] } }
      },
      {
        Sid      = "RequireSessionDocumentAuthorization"
        Effect   = "Deny"
        Action   = "ssm:StartSession"
        Resource = "arn:${data.aws_partition.current.partition}:ec2:*:*:instance/*"
        Condition = {
          BoolIfExists = { "ssm:SessionDocumentAccessCheck" = "false" }
          ArnNotLike   = { "aws:PrincipalArn" = [local.bootstrap_role, local.landing_admin] }
        }
      },
      {
        Sid       = "ReserveRunCommandForFoundationOperators"
        Effect    = "Deny"
        Action    = "ssm:SendCommand"
        Resource  = "*"
        Condition = { ArnNotLike = { "aws:PrincipalArn" = [local.bootstrap_role, local.landing_admin] } }
      },
      {
        Sid       = "ReserveBedrockRuntimeForWorkload"
        Effect    = "Deny"
        Action    = ["bedrock:InvokeModel*", "bedrock:CreateModelInvocationJob", "bedrock:InvokeAgent"]
        Resource  = "*"
        Condition = { ArnNotLike = { "aws:PrincipalArn" = local.runtime_roles } }
      },
      {
        Sid      = "BlockPayloadLoggingAndLocalAuditTampering"
        Effect   = "Deny"
        Action   = ["bedrock:PutModelInvocationLoggingConfiguration", "cloudtrail:StopLogging", "cloudtrail:DeleteTrail"]
        Resource = "*"
      },
    ]
    security = [
      {
        Sid    = "ReserveAuditBucketAdministration"
        Effect = "Deny"
        Action = [
          "s3:DeleteBucket", "s3:DeleteBucketPolicy", "s3:PutBucketPolicy", "s3:PutBucketPublicAccessBlock",
          "s3:PutBucketVersioning", "s3:PutEncryptionConfiguration", "s3:PutLifecycleConfiguration",
          "s3:PutBucketAcl", "s3:DeleteObject", "s3:DeleteObjectVersion",
        ]
        Resource  = ["arn:${data.aws_partition.current.partition}:s3:::private-bedrock-mcp-audit-*", "arn:${data.aws_partition.current.partition}:s3:::private-bedrock-mcp-audit-*/*"]
        Condition = { ArnNotLike = { "aws:PrincipalArn" = [local.bootstrap_role, local.landing_admin] } }
      },
    ]
    finance = [
      {
        Sid       = "ReserveBillingAdministration"
        Effect    = "Deny"
        Action    = ["billing:Put*", "billing:Update*", "payments:MakePayment", "invoicing:Put*"]
        Resource  = "*"
        Condition = { ArnNotLike = { "aws:PrincipalArn" = [local.bootstrap_role, local.landing_admin] } }
      },
    ]
  }
  core_role_safeguard = {
    Sid    = "ProtectReservedRoles"
    Effect = "Deny"
    Action = [
      "iam:CreateRole", "iam:DeleteRole", "iam:UpdateAssumeRolePolicy",
      "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:AttachRolePolicy", "iam:DetachRolePolicy",
      "iam:PutRolePermissionsBoundary", "iam:DeleteRolePermissionsBoundary", "iam:UpdateRole",
    ]
    Resource  = local.protected_roles
    Condition = { ArnNotLike = { "aws:PrincipalArn" = [local.bootstrap_role, local.landing_admin] } }
  }
  runtime_safeguard = merge(local.core_role_safeguard, {
    Sid       = "ReserveWorkloadRoleAtDeployment"
    Resource  = local.runtime_roles
    Condition = { ArnNotLike = { "aws:PrincipalArn" = local.workload_core } }
  })
  human_role_safeguard = merge(local.core_role_safeguard, {
    Resource = [for arn in local.protected_roles : arn if !contains(local.runtime_roles, arn)]
  })
}

resource "aws_organizations_policy" "ou" {
  for_each    = local.scps
  name        = "private-bedrock-mcp-${each.key}"
  description = "Member OU guardrails for the private Bedrock MCP reference architecture"
  type        = "SERVICE_CONTROL_POLICY"
  content = jsonencode({
    Version   = "2012-10-17"
    Statement = concat(each.value, [local.human_role_safeguard], each.key == "workloads" ? [local.runtime_safeguard] : [])
  })
}

resource "aws_organizations_policy_attachment" "ou" {
  for_each  = aws_organizations_policy.ou
  target_id = aws_organizations_organizational_unit.branch[each.key].id
  policy_id = each.value.id
}
