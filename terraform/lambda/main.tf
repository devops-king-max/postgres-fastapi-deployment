data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs                  = slice(data.aws_availability_zones.available.names, 0, var.az_count)
  public_subnet_cidrs  = [for i in range(var.az_count) : cidrsubnet(var.vpc_cidr, 8, i)]
  private_subnet_cidrs = [for i in range(var.az_count) : cidrsubnet(var.vpc_cidr, 8, i + 100)]
}

module "vpc" {
  source = "../modules/vpc"

  name                 = var.name
  vpc_cidr             = var.vpc_cidr
  azs                  = local.azs
  public_subnet_cidrs  = local.public_subnet_cidrs
  private_subnet_cidrs = local.private_subnet_cidrs
  # The function needs only the database and Secrets Manager (via an
  # endpoint). Logs and the image pull do not pass through the VPC.
  enable_nat_gateway = false
  tags               = var.tags
}

module "ecr" {
  source = "../modules/ecr"

  name = var.name
  # A trial stack: destroy must not stop on leftover images.
  force_delete = true
  tags         = var.tags
}

module "rds" {
  source = "../modules/rds"

  name                       = var.name
  vpc_id                     = module.vpc.vpc_id
  subnet_ids                 = module.vpc.private_subnet_ids
  allowed_security_group_ids = [module.lambda.security_group_id]
  password                   = var.db_password
  multi_az                   = var.db_multi_az
  create_read_replica        = var.db_create_read_replica
  replica_availability_zone  = module.vpc.availability_zones[1]
  tags                       = var.tags
}

module "lambda" {
  source = "../modules/lambda"

  name                       = var.name
  vpc_id                     = module.vpc.vpc_id
  subnet_ids                 = module.vpc.private_subnet_ids
  image_uri                  = "${module.ecr.repository_url}:${var.image_tag}"
  architecture               = "arm64"
  memory_size                = var.lambda_memory_size
  reserved_concurrency       = var.lambda_reserved_concurrency
  db_secret_arn              = module.rds.secret_arn
  database_security_group_id = module.rds.security_group_id

  environment = {
    APP_ENV      = "lambda"
    APP_VERSION  = var.image_tag
    DB_HOST      = module.rds.address
    DB_READ_HOST = coalesce(module.rds.read_address, module.rds.address)
    DB_PORT      = tostring(module.rds.port)
    DB_NAME      = module.rds.db_name
    DB_USER      = module.rds.username
  }

  tags = var.tags
}

module "api" {
  source = "../modules/api_gateway"

  name             = var.name
  function_name    = module.lambda.function_name
  alias_name       = module.lambda.alias_name
  alias_invoke_arn = module.lambda.alias_invoke_arn
  tags             = var.tags
}
