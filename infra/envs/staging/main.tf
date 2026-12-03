# staging: every release lands here automatically. May be destroyed and rebuilt at any
# time. Taken over from the single environment with `moved` blocks, see
# docs/environments.md (Auftrag 324-2, Teil 2).
#
#   cd infra/envs/staging && tofu init && tofu plan

terraform {
  required_version = ">= 1.10"

  # own state per environment: a `tofu destroy` here cannot touch prod
  backend "s3" {
    bucket       = "tictactest-tfstate-471112545731"
    key          = "tictactest/staging/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
  }
}

provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = {
      Project     = "tictactest"
      Environment = "staging"
    }
  }
}

module "tictactest" {
  source = "../../modules/tictactest"

  environment      = "staging"
  instance_type    = "t3.micro"
  show_environment = true
  protect          = false
}
