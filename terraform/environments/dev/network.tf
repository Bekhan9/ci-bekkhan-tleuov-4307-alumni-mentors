terraform {
  required_version = ">= 1.7.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.100.0"
    }
  }
}
provider "aws" {
  region = "us-east-1"
  default_tags { tags = local.common_tags }
}
module "network" {
  source = "../../modules/network"
  prefix = local.resource_prefix
  cidr   = local.vpc_cidr
}
output "network" { value = module.network.details }
