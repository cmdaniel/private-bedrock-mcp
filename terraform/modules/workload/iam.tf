data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}

locals {
  name      = "private-bedrock-mcp-${var.environment}"
  model_arn = "arn:${data.aws_partition.current.partition}:bedrock:${var.region}::foundation-model/${var.model_id}"
}

resource "aws_iam_role" "runtime" {
  name = "${local.name}-runtime"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "runtime" {
  role = aws_iam_role.runtime.name
  name = "${local.name}-runtime"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ManagedNodeSessionChannel"
        Effect   = "Allow"
        Action   = ["ssm:UpdateInstanceInformation", "ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel", "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel"]
        Resource = "*"
      },
      {
        Sid       = "InvokeOneModelFromOneEndpoint"
        Effect    = "Allow"
        Action    = "bedrock:InvokeModel"
        Resource  = local.model_arn
        Condition = { StringEquals = { "aws:SourceVpce" = aws_vpc_endpoint.interface["bedrock-runtime"].id } }
      }
    ]
  })
}

resource "aws_iam_instance_profile" "runtime" {
  name = local.name
  role = aws_iam_role.runtime.name
}

resource "aws_ssm_document" "mcp_port" {
  name            = "${local.name}-port"
  document_type   = "Session"
  document_format = "JSON"
  content = jsonencode({
    schemaVersion = "1.0"
    description   = "Fixed local MCP port; no shell, host, or remote-port parameters"
    sessionType   = "Port"
    parameters = {
      localPortNumber = { type = "String", default = "8765", allowedPattern = "^[0-9]{1,5}$" }
    }
    properties = {
      type            = "LocalPortForwarding"
      portNumber      = "8765"
      localPortNumber = "{{ localPortNumber }}"
    }
  })
}

resource "aws_iam_policy" "tunnel_client" {
  name        = "${local.name}-tunnel-client"
  description = "Attach to dedicated federated MCP tunnel users"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "StartOnlyWithApprovedDocument"
        Effect    = "Allow"
        Action    = "ssm:StartSession"
        Resource  = aws_instance.mcp.arn
        Condition = { Bool = { "ssm:SessionDocumentAccessCheck" = "true" } }
      },
      {
        Effect   = "Allow"
        Action   = ["ssm:StartSession", "ssm:GetDocument"],
        Resource = aws_ssm_document.mcp_port.arn
      },
      {
        Sid      = "UseOnlyOwnSessionsForThisInstance"
        Effect   = "Allow"
        Action   = ["ssmmessages:OpenDataChannel", "ssm:TerminateSession"]
        Resource = "arn:${data.aws_partition.current.partition}:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:session/*"
        Condition = { StringEquals = {
          "ssm:resourceTag/aws:ssmmessages:session-id" = "$${aws:userid}"
          "ssm:resourceTag/aws:ssmmessages:target-id"  = aws_instance.mcp.id
        } }
      }
    ]
  })
}
