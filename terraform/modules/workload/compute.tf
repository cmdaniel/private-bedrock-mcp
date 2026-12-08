data "aws_ssm_parameter" "ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

locals {
  app_dir = "/opt/private-bedrock-mcp"
  source_files = {
    for filename in fileset("${path.module}/../../../app", "*") :
    "app/${filename}" => file("${path.module}/../../../app/${filename}")
  }
  app_files = merge(local.source_files, {
    "digests.json" = jsonencode(var.principal_token_digests)
  })
  service = <<-UNIT
    [Unit]
    Description=Private Bedrock MCP server
    After=network-online.target
    Wants=network-online.target

    [Service]
    Type=simple
    WorkingDirectory=${local.app_dir}
    ExecStart=/usr/bin/python3 -m app.server --digests ${local.app_dir}/digests.json --backend ${var.model_backend} --region ${var.region} --model-id ${var.model_id}
    DynamicUser=yes
    NoNewPrivileges=yes
    PrivateTmp=yes
    ProtectSystem=strict
    ProtectHome=yes
    ProtectKernelTunables=yes
    ProtectKernelModules=yes
    ProtectControlGroups=yes
    RestrictAddressFamilies=AF_INET AF_UNIX
    Environment=PYTHONDONTWRITEBYTECODE=1
    Environment=HOME=/tmp
    UMask=0077
    Restart=on-failure

    [Install]
    WantedBy=multi-user.target
  UNIT
  cloud_config = {
    write_files = concat(
      [for filename, body in local.app_files : {
        path        = "${local.app_dir}/${filename}"
        permissions = "0444"
        content     = body
      }],
      [{
        path        = "/etc/systemd/system/private-bedrock-mcp.service"
        permissions = "0644"
        content     = local.service
      }]
    )
    runcmd = [
      ["systemctl", "daemon-reload"],
      ["systemctl", "enable", "--now", "private-bedrock-mcp.service"],
    ]
  }
  user_data = base64gzip("#cloud-config\n${yamlencode(local.cloud_config)}")
}

resource "aws_instance" "mcp" {
  ami                         = nonsensitive(data.aws_ssm_parameter.ami.value)
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.private.id
  associate_public_ip_address = false
  vpc_security_group_ids      = [aws_security_group.instance.id]
  iam_instance_profile        = aws_iam_instance_profile.runtime.name
  user_data_base64            = local.user_data
  user_data_replace_on_change = true
  monitoring                  = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  root_block_device {
    encrypted             = true
    volume_type           = "gp3"
    delete_on_termination = true
  }

  lifecycle {
    precondition {
      # 16 KiB raw EC2 user data. Leave space below the base64-encoded ceiling.
      condition     = length(local.user_data) <= 21844
      error_message = "Compressed cloud-init exceeds the EC2 user-data limit."
    }
  }
  depends_on = [aws_route_table_association.isolated, aws_iam_role_policy.runtime,
  aws_vpc_security_group_ingress_rule.endpoint_https, aws_vpc_security_group_egress_rule.endpoint_https]
}
