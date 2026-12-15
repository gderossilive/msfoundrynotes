#!/usr/bin/env bash

set -Eeuo pipefail

fail() {
  printf '[FAIL] %s\n' "$1" >&2
  exit 1
}

if [[ $# -ne 1 ]]; then
  printf 'Usage: bash %s <scenario-lane-directory>\n' "$0" >&2
  exit 2
fi

scenario_root=$(cd "$1" && pwd)
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo_root/scripts/scenario-metadata.sh"
resolve_scenario_lane "$repo_root" "${scenario_root#"$repo_root/scenarios/"}"
[[ "$SCENARIO_LAYER_ID" == 01 ]] || fail 'Agent creation is supported only in layer 01.'

for required_command in az azd jq; do
  command -v "$required_command" >/dev/null || fail "Required command is missing: $required_command"
done

environment_args=()
if [[ -n "${AZURE_ENV_NAME:-}" ]]; then
  environment_args=(--environment "$AZURE_ENV_NAME")
fi
environment=$(cd "$scenario_root" && azd env get-values "${environment_args[@]}" --output json)
skip_creation="${AZURE_SKIP_AGENT_CREATION:-$(jq -r '.AZURE_SKIP_AGENT_CREATION // "false"' <<<"$environment")}"
case "$skip_creation" in
  true)
    printf '[SKIP] Agent creation explicitly disabled. Run this script from a connected host to complete deployment.\n'
    exit 0
    ;;
  false) ;;
  *) fail 'AZURE_SKIP_AGENT_CREATION must be true or false.' ;;
esac

required_value() {
  jq -er --arg key "$1" '.[$key] | strings | select(length > 0)' <<<"$environment" \
    || fail "Missing $1 in the lane environment. Complete infrastructure provisioning first."
}

account=$(required_value AZURE_AI_ACCOUNT_NAME)
project=$(required_value AZURE_AI_PROJECT_NAME)
model=$(required_value AZURE_AI_MODEL_DEPLOYMENT_NAME)
subscription=$(required_value AZURE_SUBSCRIPTION_ID)
[[ "$account" =~ ^[a-zA-Z0-9-]+$ && "$project" =~ ^[a-zA-Z0-9._-]+$ ]] \
  || fail 'Invalid Foundry account or project name in the lane environment.'
endpoint="https://${account}.services.ai.azure.com/api/projects/${project}"
manifest="$SCENARIO_LEVEL_DIR/app/agent.json"
jq -e '(.name | type == "string" and test("^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$"))
  and (.instructions | type == "string" and length > 0)' "$manifest" >/dev/null \
  || fail "Invalid agent manifest: $manifest"
agent_name=$(jq -r '.name' "$manifest")
definition=$(jq -c --arg model "$model" '{kind: "prompt", model: $model, instructions: .instructions}' "$manifest")

foundry_request() {
  if ! az rest --subscription "$subscription" --resource https://ai.azure.com --output json "$@"; then
    fail 'Foundry agent request failed. Check Azure CLI login, Foundry User (formerly Azure AI User) permissions on this project, and private DNS/VNet connectivity. Infrastructure may already be provisioned; rerun create-agent.sh after resolving the error.'
  fi
}

create_agent() {
  local page cursor='' next_cursor existing_version='' response body action
  while :; do
    page=$(foundry_request --method get --url "${endpoint}/agents?api-version=v1&limit=100${cursor}")
    jq -e '.data | type == "array"' <<<"$page" >/dev/null || fail 'Invalid Foundry agents list response.'
    if jq -e --arg name "$agent_name" '.data[] | select(.name == $name)' <<<"$page" >/dev/null; then
      response=$(foundry_request --method get --url "${endpoint}/agents/${agent_name}/versions?api-version=v1&limit=1&order=desc")
      jq -e '.data | type == "array"' <<<"$response" >/dev/null || fail 'Invalid Foundry agent versions response.'
      existing_version=$(jq -c '.data[0] // empty' <<<"$response")
      break
    fi
    [[ $(jq -r '.has_more // false' <<<"$page") == true ]] || break
    next_cursor=$(jq -er '(.last_id // .data[-1].id) | strings | select(length > 0)' <<<"$page" \
      | jq -sRr 'rtrimstr("\n") | @uri')
    [[ "&after=$next_cursor" != "$cursor" ]] || fail 'Foundry agent pagination did not advance.'
    cursor="&after=$next_cursor"
  done

  if [[ -n "$existing_version" ]] && jq -e --argjson desired "$definition" \
    '.definition.kind == $desired.kind and .definition.model == $desired.model
    and .definition.instructions == $desired.instructions and ((.definition.tools // []) | length == 0)' \
    <<<"$existing_version" >/dev/null; then
    response="$existing_version"
    action='Reusing unchanged agent'
  else
    body=$(jq -cn --argjson definition "$definition" '{definition: $definition}')
    response=$(foundry_request --method post \
      --url "${endpoint}/agents/${agent_name}/versions?api-version=v1" \
      --headers Content-Type=application/json --body "$body")
    action='Created agent version for'
  fi

  jq -e --arg name "$agent_name" '.name == $name and (.version | type == "string" and length > 0)' \
    <<<"$response" >/dev/null || fail 'Invalid Foundry agent version response; no successful result will be persisted.'
  agent_version=$(jq -r '.version' <<<"$response")
  printf '[PASS] %s %s.\n' "$action" "$agent_name"
}

create_agent
for output_name in AZURE_AI_PROJECT_ENDPOINT AZURE_AI_AGENT_NAME AZURE_AI_AGENT_VERSION; do
  case "$output_name" in
    AZURE_AI_PROJECT_ENDPOINT) output_value="$endpoint" ;;
    AZURE_AI_AGENT_NAME) output_value="$agent_name" ;;
    AZURE_AI_AGENT_VERSION) output_value="$agent_version" ;;
  esac
  (cd "$scenario_root" && azd env set "$output_name" "$output_value" "${environment_args[@]}")
done
printf 'Foundry agent: %s:%s (project: %s).\n' "$agent_name" "$agent_version" "$project"