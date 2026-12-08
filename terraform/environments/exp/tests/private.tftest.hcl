mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111111111111" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111111111111:role/private-bedrock-mcp-exp-runtime" }
  }
  mock_resource "aws_vpc_endpoint" {
    defaults = { id = "vpce-0123456789abcdef0" }
  }
}

run "exp_root" {
  command = plan

  variables {
    account_id              = "111111111111"
    model_backend           = "fixture"
    principal_token_digests = { north-viewer = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" }
  }

  assert {
    condition     = output.connection.region == "eu-west-2" && output.connection.url == "http://127.0.0.1:8765/mcp"
    error_message = "The demo root must connect over IPv4 loopback."
  }
}

run "workload_invariants" {
  command = plan

  module {
    source = "../../modules/workload"
  }

  variables {
    environment             = "exp"
    region                  = "eu-west-2"
    vpc_cidr                = "10.91.0.0/24"
    model_id                = "anthropic.claude-sonnet-4-6"
    instance_type           = "t3.micro"
    model_backend           = "fixture"
    principal_token_digests = { north-viewer = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" }
  }

  assert {
    condition = (
      !aws_instance.mcp.associate_public_ip_address &&
      !aws_subnet.private.map_public_ip_on_launch &&
      aws_instance.mcp.metadata_options[0].http_tokens == "required" &&
      aws_instance.mcp.root_block_device[0].encrypted &&
      length(aws_route_table.isolated.route) == 0 &&
      length(aws_security_group.instance.ingress) == 0
    )
    error_message = "EC2 must stay isolated with IMDSv2 and an encrypted root volume."
  }

  assert {
    condition = alltrue([for endpoint in aws_vpc_endpoint.interface :
      endpoint.private_dns_enabled && endpoint.vpc_endpoint_type == "Interface"
    ]) && length(aws_vpc_endpoint.interface) == 3 && aws_vpc_security_group_egress_rule.endpoint_https.to_port == 443
    error_message = "The workload requires only the three private AWS endpoints."
  }

  assert {
    condition = (
      jsondecode(aws_ssm_document.mcp_port.content).sessionType == "Port" &&
      jsondecode(aws_ssm_document.mcp_port.content).properties.portNumber == "8765" &&
      toset(keys(jsondecode(aws_ssm_document.mcp_port.content).parameters)) == toset(["localPortNumber"])
    )
    error_message = "Tunnel callers must be unable to change the target host or service port."
  }
}
