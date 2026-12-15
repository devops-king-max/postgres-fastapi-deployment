output "api_url" {
  description = "Base URL of the API (default execute-api endpoint)."
  value       = module.api.api_endpoint
}

output "ecr_repository_url" {
  description = "Push the linux/arm64 image here."
  value       = module.ecr.repository_url
}

output "function_name" {
  description = "Lambda function name."
  value       = module.lambda.function_name
}

output "live_version" {
  description = "Function version the live alias points to."
  value       = module.lambda.version
}

output "lambda_security_group_id" {
  description = "Security group of the function's ENIs."
  value       = module.lambda.security_group_id
}

output "lambda_log_group" {
  description = "Function log group."
  value       = module.lambda.log_group_name
}

output "db_instance_identifier" {
  description = "RDS primary identifier."
  value       = module.rds.instance_identifier
}

output "db_replica_identifier" {
  description = "RDS read replica identifier, or null."
  value       = module.rds.replica_identifier
}
