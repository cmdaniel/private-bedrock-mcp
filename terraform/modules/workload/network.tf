resource "aws_vpc" "private" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
}

resource "aws_subnet" "private" {
  vpc_id                  = aws_vpc.private.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 4, 0)
  map_public_ip_on_launch = false
}

resource "aws_route_table" "isolated" {
  vpc_id = aws_vpc.private.id
  route  = []
}

resource "aws_route_table_association" "isolated" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.isolated.id
}

resource "aws_security_group" "instance" {
  name        = "${local.name}-instance"
  description = "Zero ingress; HTTPS only to private endpoint ENIs"
  vpc_id      = aws_vpc.private.id
  ingress     = []
}

resource "aws_security_group" "endpoints" {
  name        = "${local.name}-endpoints"
  description = "Private AWS endpoint ENIs"
  vpc_id      = aws_vpc.private.id
}

resource "aws_vpc_security_group_ingress_rule" "endpoint_https" {
  security_group_id            = aws_security_group.endpoints.id
  referenced_security_group_id = aws_security_group.instance.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}

resource "aws_vpc_security_group_egress_rule" "endpoint_https" {
  security_group_id            = aws_security_group.instance.id
  referenced_security_group_id = aws_security_group.endpoints.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}

resource "aws_vpc_endpoint" "interface" {
  for_each            = toset(["ssm", "ssmmessages", "bedrock-runtime"])
  vpc_id              = aws_vpc.private.id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = [aws_subnet.private.id]
  security_group_ids  = [aws_security_group.endpoints.id]

  policy = each.key == "bedrock-runtime" ? jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = "*"
      Action    = "bedrock:InvokeModel"
      Resource  = local.model_arn
      Condition = { ArnEquals = { "aws:PrincipalArn" = aws_iam_role.runtime.arn } }
    }]
  }) : null
}
