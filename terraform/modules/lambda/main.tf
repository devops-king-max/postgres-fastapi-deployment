data "aws_region" "current" {}

locals {
  # Lambda Web Adapter settings (the adapter binary is baked into the image).
  adapter_environment = {
    AWS_LWA_PORT                 = tostring(var.app_port)
    AWS_LWA_READINESS_CHECK_PATH = var.readiness_path
    # The adapter's default pass-through path is /events, which is a real
    # route of this app (POST /events inserts a row). Any non-HTTP invocation
    # (a console test event, a future queue trigger) would otherwise land there.
    AWS_LWA_PASS_THROUGH_PATH = "/_lwa/passthrough"
  }
}

# --- Logs --------------------------------------------------------------------

# Created by Terraform before the function, so retention is set and destroy
# removes it (Lambda would otherwise create it on first write, unmanaged).
resource "aws_cloudwatch_log_group" "this" {
  name              = "/aws/lambda/${var.name}"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

# --- IAM ---------------------------------------------------------------------

data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "this" {
  name_prefix        = "${var.name}-"
  assume_role_policy = data.aws_iam_policy_document.assume.json
  tags               = var.tags
}

# ENI management for VPC access. The ec2:*NetworkInterface* actions cannot be
# scoped below "*" (AWS limitation), so the managed policy is as narrow as an
# inline one would be.
resource "aws_iam_role_policy_attachment" "vpc_access" {
  role       = aws_iam_role.this.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

data "aws_iam_policy_document" "app" {
  statement {
    sid       = "ReadDbSecret"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [var.db_secret_arn]
  }
}

resource "aws_iam_role_policy" "app" {
  name   = "app"
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.app.json
}

# --- Network -----------------------------------------------------------------

resource "aws_security_group" "lambda" {
  name_prefix = "${var.name}-fn-"
  description = "Lambda ENIs: egress to the database and the Secrets Manager endpoint only"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-fn" })

  lifecycle {
    create_before_destroy = true
  }
}

# No ingress rule: API Gateway invokes the function through IAM, not the VPC.
resource "aws_vpc_security_group_egress_rule" "database" {
  security_group_id            = aws_security_group.lambda.id
  referenced_security_group_id = var.database_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  description                  = "PostgreSQL"
}

resource "aws_vpc_security_group_egress_rule" "secrets_endpoint" {
  security_group_id            = aws_security_group.lambda.id
  referenced_security_group_id = aws_security_group.endpoint.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  description                  = "Secrets Manager interface endpoint"
}

resource "aws_security_group" "endpoint" {
  name_prefix = "${var.name}-vpce-"
  description = "Secrets Manager interface endpoint: HTTPS from the function only"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-vpce" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "endpoint_from_lambda" {
  security_group_id            = aws_security_group.endpoint.id
  referenced_security_group_id = aws_security_group.lambda.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  description                  = "HTTPS from the function"
}

# There is no NAT gateway: this endpoint is the function's only way to an AWS
# API. Private DNS makes the normal secretsmanager hostname resolve to it.
resource "aws_vpc_endpoint" "secretsmanager" {
  vpc_id              = var.vpc_id
  service_name        = "com.amazonaws.${data.aws_region.current.name}.secretsmanager"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = var.subnet_ids
  security_group_ids  = [aws_security_group.endpoint.id]
  private_dns_enabled = true
  tags                = merge(var.tags, { Name = "${var.name}-secretsmanager" })
}

# --- Function ----------------------------------------------------------------

resource "aws_lambda_function" "this" {
  function_name = var.name
  role          = aws_iam_role.this.arn
  package_type  = "Image"
  image_uri     = var.image_uri
  architectures = [var.architecture]
  memory_size   = var.memory_size
  timeout       = var.timeout
  # Every apply that changes code or config publishes a numbered version, so
  # a rollback is moving the alias back.
  publish                        = true
  reserved_concurrent_executions = var.reserved_concurrency

  environment {
    variables = merge(var.environment, local.adapter_environment, {
      DB_SECRET_ARN = var.db_secret_arn
    })
  }

  vpc_config {
    subnet_ids         = var.subnet_ids
    security_group_ids = [aws_security_group.lambda.id]
  }

  tags = var.tags

  # Same trap as the ECS service (commit 959330b): without these, the function
  # can be created before its role may create ENIs or read the secret, and the
  # create call or the first cold start fails. The endpoint must exist before
  # the first cold start reads the secret.
  depends_on = [
    aws_iam_role_policy_attachment.vpc_access,
    aws_iam_role_policy.app,
    aws_cloudwatch_log_group.this,
    aws_vpc_endpoint.secretsmanager,
  ]
}

resource "aws_lambda_alias" "live" {
  name             = "live"
  description      = "Version that serves traffic; API Gateway invokes this alias."
  function_name    = aws_lambda_function.this.function_name
  function_version = aws_lambda_function.this.version
}
