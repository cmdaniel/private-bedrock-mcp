variable "account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "Use the dedicated environment's 12-digit AWS account ID."
  }
}

variable "region" {
  type    = string
  default = "eu-west-2"
  validation {
    condition     = can(regex("^[a-z]{2}-[a-z]+-[0-9]$", var.region))
    error_message = "Use an AWS commercial region."
  }
}

variable "model_id" {
  type    = string
  default = "anthropic.claude-sonnet-4-6"
  validation {
    condition     = can(regex("^anthropic[.]claude-[a-z0-9][a-z0-9.:-]*$", var.model_id))
    error_message = "Specify an in-Region Claude foundation model ID supported by Bedrock Runtime."
  }
}

variable "model_backend" {
  type    = string
  default = "bedrock"
  validation {
    condition     = contains(["bedrock", "fixture"], var.model_backend)
    error_message = "Choose bedrock or fixture."
  }
}

variable "principal_token_digests" {
  type      = map(string)
  sensitive = true
}
