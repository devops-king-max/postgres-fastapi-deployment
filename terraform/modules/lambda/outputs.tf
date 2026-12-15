output "function_name" {
  description = "Lambda function name."
  value       = aws_lambda_function.this.function_name
}

output "alias_name" {
  description = "Alias that serves traffic."
  value       = aws_lambda_alias.live.name
}

output "alias_arn" {
  description = "Qualified ARN of the live alias."
  value       = aws_lambda_alias.live.arn
}

output "alias_invoke_arn" {
  description = "Invoke ARN of the live alias, for the API Gateway integration."
  value       = aws_lambda_alias.live.invoke_arn
}

output "version" {
  description = "Published version the alias points to."
  value       = aws_lambda_function.this.version
}

output "security_group_id" {
  description = "Security group of the function's ENIs (allow it on the database)."
  value       = aws_security_group.lambda.id
}

output "log_group_name" {
  description = "CloudWatch log group of the function."
  value       = aws_cloudwatch_log_group.this.name
}
