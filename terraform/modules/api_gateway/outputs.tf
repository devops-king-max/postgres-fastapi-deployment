output "api_id" {
  description = "HTTP API ID (CloudWatch ApiId dimension)."
  value       = aws_apigatewayv2_api.this.id
}

output "api_endpoint" {
  description = "Default execute-api URL."
  value       = aws_apigatewayv2_api.this.api_endpoint
}

output "access_log_group_name" {
  description = "Access log group of the default stage."
  value       = aws_cloudwatch_log_group.access.name
}
