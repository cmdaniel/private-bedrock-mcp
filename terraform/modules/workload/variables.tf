terraform {
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

variable "environment" { type = string }
variable "region" { type = string }
variable "vpc_cidr" { type = string }
variable "model_id" { type = string }
variable "instance_type" { type = string }
variable "model_backend" { type = string }

variable "principal_token_digests" {
  type      = map(string)
  sensitive = true
  validation {
    condition = (
      length(var.principal_token_digests) > 0 &&
      alltrue([for key, digest in var.principal_token_digests :
        contains(["north-viewer", "north-reviewer", "south-reviewer"], key) && can(regex("^[a-f0-9]{64}$", digest))
      ]) &&
      length(distinct(values(var.principal_token_digests))) == length(var.principal_token_digests)
    )
    error_message = "Provide unique SHA-256 digests for known demo principals."
  }
}
