variable "name" {
  type = string
}

variable "account_id" {
  type = string
}

variable "environment" {
  type = string

  validation {
    condition     = contains(["dev", "test", "prod"], var.environment)
    error_message = "environment must be dev, test or prod."
  }
}

variable "cicd_account_id" {
  type = string
}

variable "security_account_id" {
  type = string
}

variable "baseline" {
  type = object({
    password_min_length    = number
    password_max_age_days  = number
    ebs_default_encryption = bool
    s3_block_public_access = bool
    vpc_flow_logs          = bool
  })
}

variable "network" {
  type = object({
    vpc_cidr = string
    az_count = number
  })
}

variable "shared" {
  type = object({
    flow_log_bucket_arn = string
    transit_gateway_id  = string
  })
}

variable "deployer" {
  type = object({
    managed_policy_arns = list(string)
    use_boundary        = bool
  })
}
