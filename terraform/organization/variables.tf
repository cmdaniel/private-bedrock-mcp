variable "management_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.management_account_id))
    error_message = "Supply the Organizations management account ID."
  }
}

variable "region" {
  type    = string
  default = "eu-west-2"
}

variable "create_organization" {
  type        = bool
  default     = false
  description = "Create an all-features organization from a standalone management account."
}

variable "member_emails" {
  type        = map(string)
  sensitive   = true
  default     = {}
  description = "Optional unique account emails for new accounts, or account metadata managed via explicit import."
  validation {
    condition = alltrue([
      for key, email in var.member_emails :
      contains(["exp", "preprod", "prod", "log_archive", "security", "finance"], key) && can(regex("^[^@ ]+@[^@ ]+[.][^@ ]+$", email))
    ]) && length(distinct(values(var.member_emails))) == length(var.member_emails)
    error_message = "Use unique email addresses and known account purpose keys."
  }
}
