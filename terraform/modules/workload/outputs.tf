output "connection" {
  value = {
    region            = var.region
    instance_id       = aws_instance.mcp.id
    private_ip        = aws_instance.mcp.private_ip
    document_name     = aws_ssm_document.mcp_port.name
    tunnel_policy_arn = aws_iam_policy.tunnel_client.arn
    url               = "http://127.0.0.1:8765/mcp"
  }
}
