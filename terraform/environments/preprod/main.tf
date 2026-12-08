terraform {
  required_version = ">= 1.10, < 2.0"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

provider "aws" {
  region              = var.region
  allowed_account_ids = [var.account_id]
  default_tags {
    tags = {
      Project     = "private-bedrock-mcp"
      Environment = "preprod"
      DataClass   = "synthetic"
    }
  }
}

module "workload" {
  source                  = "../../modules/workload"
  environment             = "preprod"
  region                  = var.region
  vpc_cidr                = var.vpc_cidr
  model_id                = var.model_id
  model_backend           = var.model_backend
  instance_type           = "t3.small"
  principal_token_digests = var.principal_token_digests
}

output "connection" {
  value = module.workload.connection
}

variable "vpc_cidr" {
  type    = string
  default = "10.92.0.0/24"
  validation {
    condition     = can(cidrnetmask(var.vpc_cidr)) && can(cidrsubnet(var.vpc_cidr, 4, 0))
    error_message = "Supply an IPv4 CIDR."
  }
}
