variable "name" {
  description = "API name; also the prefix of its access log group."
  type        = string
}

variable "function_name" {
  description = "Lambda function the API invokes."
  type        = string
}

variable "alias_name" {
  description = "Lambda alias the API invokes (the invoke permission is scoped to it)."
  type        = string
}

variable "alias_invoke_arn" {
  description = "Invoke ARN of that alias."
  type        = string
}

variable "integration_timeout_ms" {
  description = "Integration timeout (max 30000 for HTTP APIs). Keep it above the function timeout so the function, not the gateway, ends a slow request."
  type        = number
  default     = 20000

  validation {
    condition     = var.integration_timeout_ms >= 50 && var.integration_timeout_ms <= 30000
    error_message = "HTTP API integration timeout must be 50-30000 ms."
  }
}

variable "throttling_rate_limit" {
  description = "Steady-state requests per second for the default route."
  type        = number
  default     = 50
}

variable "throttling_burst_limit" {
  description = "Burst requests for the default route."
  type        = number
  default     = 100
}

variable "disable_execute_api_endpoint" {
  description = "True once a custom domain fronts the API, so clients cannot bypass it."
  type        = bool
  default     = false
}

variable "log_retention_days" {
  description = "Retention of the access log group."
  type        = number
  default     = 30
}

variable "tags" {
  description = "Tags merged onto every resource."
  type        = map(string)
  default     = {}
}
