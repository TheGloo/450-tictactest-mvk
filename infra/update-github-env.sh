#!/usr/bin/env bash
# After `tofu apply`: copies the outputs the pipeline needs into the GitHub Environment of
# the same name. Creates the environment if it does not exist yet. The values are not
# secret (see infra/modules/tictactest/outputs.tf), so they are Variables, not Secrets.
#
# Usage: infra/update-github-env.sh <staging|prod>
# Needs tofu, the GitHub CLI (gh auth login) and AWS credentials (to read the state).
set -euo pipefail

env=${1:-}
case "$env" in
  staging | prod) ;;
  *) echo "usage: $0 <staging|prod>" >&2; exit 2 ;;
esac

cd "$(dirname "$0")/envs/$env"

# the state must belong to the environment it is written to
[[ "$(tofu output -raw environment)" == "$env" ]] || { echo "state is not $env" >&2; exit 1; }

# there is no gh command for environments, the REST API creates it. Only if it is missing:
# a PUT without body would reset the protection rules of prod (infra/github-protection.sh).
gh api "repos/{owner}/{repo}/environments/$env" --silent 2>/dev/null \
  || gh api --method PUT "repos/{owner}/{repo}/environments/$env" --silent

# same names in every environment: the deploy job is the same, only `environment:` differs
for name in instance_id artifact_bucket frontend_bucket web_console_url frontend_url; do
  value=$(tofu output -raw "$name")
  gh variable set "${name^^}" --env "$env" --body "$value"
  echo "$env: ${name^^}=$value"
done
