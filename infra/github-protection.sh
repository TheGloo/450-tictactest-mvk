#!/usr/bin/env bash
# Protection rules on GitHub for the promotion and hotfix path (Auftrag 324-3, Teil 1), as
# code instead of clicks in the settings. Idempotent: run it again after changes.
#
# 1. Environment prod
#    - Required reviewers: a job with `environment: prod` waits until a reviewer approves
#      (gate ⑤ of the test concept). Only one person works on this repository, so
#      self-review stays allowed, otherwise nobody could approve.
#    - Deployment branches and tags: only runs on main (Promote, Deploy started from main)
#      and on release tags v* (also hotfix tags such as v1.6.1 on hotfix/v1.6.x) may use
#      prod. A workflow changed on a feature branch never reaches prod.
# 2. Ruleset "hotfix": hotfix/** only by pull request with green CI, like main.
# 3. Ruleset "release tags": a tag v* is never moved or deleted (RELEASE.md).
#
# Usage: infra/github-protection.sh [reviewer-login ...]   default: the logged-in gh user
# Needs the GitHub CLI with admin rights on the repository.
set -euo pipefail

reviewers=("$@")
[[ ${#reviewers[@]} -gt 0 ]] || reviewers=("$(gh api user -q .login)")
reviewer_json=$(for login in "${reviewers[@]}"; do
  printf '{"type":"User","id":%s}\n' "$(gh api "users/$login" -q .id)"
done | paste -sd, -)

# --- 1. environment prod ---
gh api --method PUT "repos/{owner}/{repo}/environments/prod" --silent --input - <<JSON
{
  "reviewers": [$reviewer_json],
  "prevent_self_review": false,
  "deployment_branch_policy": { "protected_branches": false, "custom_branch_policies": true }
}
JSON
existing=$(gh api "repos/{owner}/{repo}/environments/prod/deployment-branch-policies" \
  -q '.branch_policies[] | "\(.type) \(.name)"')
for policy in "branch main" "tag v*"; do
  if ! grep -qxF "$policy" <<< "$existing"; then
    read -r type name <<< "$policy"
    gh api --method POST "repos/{owner}/{repo}/environments/prod/deployment-branch-policies" \
      --silent -f type="$type" -f name="$name"
  fi
done

# --- 2. and 3. rulesets: create or update by name ---
ruleset() { # ruleset <name> <json>
  local id
  id=$(gh api "repos/{owner}/{repo}/rulesets" -q ".[] | select(.name == \"$1\") | .id")
  if [[ -n $id ]]; then
    gh api --method PUT "repos/{owner}/{repo}/rulesets/$id" --silent --input - <<< "$2"
  else
    gh api --method POST "repos/{owner}/{repo}/rulesets" --silent --input - <<< "$2"
  fi
}

ruleset hotfix '{
  "name": "hotfix", "target": "branch", "enforcement": "active",
  "conditions": { "ref_name": { "include": ["refs/heads/hotfix/**"], "exclude": [] } },
  "rules": [
    { "type": "pull_request", "parameters": {
        "required_approving_review_count": 0, "dismiss_stale_reviews_on_push": false,
        "require_code_owner_review": false, "require_last_push_approval": false,
        "required_review_thread_resolution": true } },
    { "type": "required_status_checks", "parameters": {
        "strict_required_status_checks_policy": false,
        "required_status_checks": [ { "context": "Build, Test, Coverage & Mutation" } ] } },
    { "type": "non_fast_forward" },
    { "type": "deletion" }
  ]
}'

ruleset "release tags" '{
  "name": "release tags", "target": "tag", "enforcement": "active",
  "conditions": { "ref_name": { "include": ["refs/tags/v*"], "exclude": [] } },
  "rules": [ { "type": "update" }, { "type": "deletion" }, { "type": "non_fast_forward" } ]
}'

echo "prod: reviewers ${reviewers[*]}, deployments only from:"
gh api "repos/{owner}/{repo}/environments/prod/deployment-branch-policies" \
  -q '.branch_policies[] | "  \(.type) \(.name)"'
echo "rulesets:"
gh api "repos/{owner}/{repo}/rulesets" -q '.[] | "  \(.name) (\(.target))"'
