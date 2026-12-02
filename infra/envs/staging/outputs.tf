# The outputs of the module, read by infra/update-github-env.sh and the deploy scripts.
# Same file in every environment (infra/envs/*/outputs.tf), same names everywhere.

output "environment" {
  value = module.tictactest.environment
}

output "frontend_url" {
  value = module.tictactest.frontend_url
}

output "web_console_url" {
  value = module.tictactest.web_console_url
}

output "version_url" {
  value = module.tictactest.version_url
}

output "instance_id" {
  value = module.tictactest.instance_id
}

output "artifact_bucket" {
  value = module.tictactest.artifact_bucket
}

output "frontend_bucket" {
  value = module.tictactest.frontend_bucket
}

output "deploy_env" {
  value = module.tictactest.deploy_env
}
