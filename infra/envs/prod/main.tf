# prod: what players use. Built from the same module as staging; gets only releases that
# were accepted on staging. Cannot be destroyed by accident (protect).
#
#   cd infra/envs/prod && tofu init && tofu plan

terraform {
  required_version = ">= 1.10"

  # own state per environment: a `tofu destroy` on staging cannot touch prod
  backend "s3" {
    bucket       = "tictactest-tfstate-471112545731"
    key          = "tictactest/prod/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
  }
}

provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = {
      Project     = "tictactest"
      Environment = "prod"
    }
  }
}

module "tictactest" {
  source = "../../modules/tictactest"

  environment = "prod"
  # same type as staging (dev/prod parity); configurable if prod needs more
  instance_type       = "t3.micro"
  show_environment    = false
  protect             = true
  frontend_versioning = true
}
