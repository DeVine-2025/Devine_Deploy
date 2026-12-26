terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = "devine"
      Env       = "prod"
      ManagedBy = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}

# svc·DB 인스턴스는 Terraform 밖(예전 CloudFormation·수동)이라 이름으로 찾는다
data "aws_instance" "svc" {
  filter {
    name   = "tag:Name"
    values = ["devine-prod-instance"]
  }
  filter {
    name   = "instance-state-name"
    values = ["running"]
  }
}

data "aws_instance" "db" {
  filter {
    name   = "tag:Name"
    values = ["devine-db-instance"]
  }
  filter {
    name   = "instance-state-name"
    values = ["running"]
  }
}
