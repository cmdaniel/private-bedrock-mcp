variable "region" {
  type    = string
  default = "eu-west-2"
}

variable "organization_id" {
  type = string
  validation {
    condition     = can(regex("^o-[a-z0-9]{10,32}$", var.organization_id))
    error_message = "Supply the AWS Organizations ID."
  }
}

variable "account_ids" {
  type = object({
    management  = string
    log_archive = string
    security    = string
    finance     = string
  })
  validation {
    condition = alltrue([for id in values(var.account_ids) : can(regex("^[0-9]{12}$", id))]) && (
      length(distinct(values(var.account_ids))) == 4
    )
    error_message = "Supply four distinct AWS account IDs."
  }
}

variable "log_archive_admin_role" {
  type    = string
  default = "OrganizationAccountAccessRole"
  validation {
    condition     = contains(["OrganizationAccountAccessRole", "PartnerFoundationAdmin"], var.log_archive_admin_role)
    error_message = "Use an archive administration role reserved by the Security OU SCP."
  }
}
