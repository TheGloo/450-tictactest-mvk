# Providers of the module. The configuration of the AWS provider (region, tags) and the
# backend (where the state lives) belong to the environment: infra/envs/<environment>.
terraform {
  # prevent_destroy from a variable (var.protect) needs OpenTofu, Terraform rejects it
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }
}
