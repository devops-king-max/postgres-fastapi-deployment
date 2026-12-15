variable "name" {
  description = "Function name; also the prefix of its role, security groups and log group."
  type        = string
}

variable "vpc_id" {
  description = "VPC the function's ENIs live in."
  type        = string
}

variable "subnet_ids" {
  description = "Private subnets for the function's ENIs, one per AZ."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2
    error_message = "Give at least two subnets (two AZs), so the function survives the loss of one AZ."
  }
}

variable "image_uri" {
  description = "Container image URI including the tag, e.g. <repo>:<git-sha>."
  type        = string
}

variable "architecture" {
  description = "arm64 or x86_64. Must match the platform the image was built for."
  type        = string
  default     = "arm64"

  validation {
    condition     = contains(["arm64", "x86_64"], var.architecture)
    error_message = "architecture must be arm64 or x86_64."
  }
}

variable "memory_size" {
  description = "Memory in MB; Lambda CPU scales with it."
  type        = number
  default     = 512
}

variable "timeout" {
  description = "Function timeout in seconds. Keep it below the API Gateway integration timeout."
  type        = number
  default     = 15
}

variable "reserved_concurrency" {
  description = "Reserved concurrency: the cap that protects the database (one DB connection per execution environment). -1 = unreserved, for accounts whose concurrency limit is too low to reserve any."
  type        = number
  default     = -1
}

variable "app_port" {
  description = "Port uvicorn listens on inside the image."
  type        = number
  default     = 8000
}

variable "readiness_path" {
  description = "Path the Lambda Web Adapter polls before the first request. Never a DB-dependent path."
  type        = string
  default     = "/health"
}

variable "environment" {
  description = "App environment variables (DB_HOST, DB_NAME, ...). Must not contain secrets."
  type        = map(string)
  default     = {}
}

variable "db_secret_arn" {
  description = "Secrets Manager secret with the DB password (JSON key password). The function may read only this secret."
  type        = string
}

variable "database_security_group_id" {
  description = "Security group of the database (or RDS Proxy) the function connects to on 5432."
  type        = string
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention for the function's log group."
  type        = number
  default     = 30
}

variable "tags" {
  description = "Tags merged onto every resource."
  type        = map(string)
  default     = {}
}
