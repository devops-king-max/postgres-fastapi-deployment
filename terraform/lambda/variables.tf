variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string
  default     = "us-east-1"
}

variable "name" {
  description = "Name prefix for all resources. Differs from the ECS stack's, so both can exist in one account."
  type        = string
  default     = "fastapi-postgres-lambda"
}

variable "vpc_cidr" {
  description = "CIDR of the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "Number of AZs (at least 2)."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2
    error_message = "Use at least 2 AZs."
  }
}

variable "image_tag" {
  description = "Tag of the image in this stack's ECR repository (built for linux/arm64)."
  type        = string
}

variable "lambda_memory_size" {
  description = "Function memory in MB."
  type        = number
  default     = 512
}

variable "lambda_reserved_concurrency" {
  description = "Reserved concurrency (the DB connection cap). -1 = unreserved: needed while the account's concurrency limit is 10, which leaves nothing to reserve."
  type        = number
  default     = -1
}

variable "db_password" {
  description = "DB master password. Null: Terraform generates one."
  type        = string
  default     = null
  sensitive   = true
}

variable "db_multi_az" {
  description = "Multi-AZ primary."
  type        = bool
  default     = true
}

variable "db_create_read_replica" {
  description = "Create the read replica."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Tags applied to all resources."
  type        = map(string)
  default = {
    Project   = "postgres-fastapi-deployment"
    Stack     = "lambda"
    ManagedBy = "terraform"
  }
}
