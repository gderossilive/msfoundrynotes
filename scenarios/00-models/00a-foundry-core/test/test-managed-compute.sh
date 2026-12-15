#!/usr/bin/env bash
# Live and e2e checks for the optional 00a Managed Compute profile.
# Both modes read a provisioned azd environment; e2e sends synthetic prompts to a billed GPU deployment.
set -Eeuo pipefail
scenario_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
app_root=$(cd "$scenario_root/../app" && pwd)
fail() { printf '[FAIL] %s\n' "$1" >&2; exit 1; }
mode="${1:---live}"
case "$mode" in --live|--e2e) ;; *) fail 'Usage: test-managed-compute.sh [--live|--e2e]' ;; esac
[[ -n "${TEST_AZD_ENV:-}" ]] || fail 'TEST_AZD_ENV is required.'

environment=$(cd "$scenario_root" && azd env get-values --environment "$TEST_AZD_ENV" --output json)
value() { jq -er --arg key "$1" '.[$key] | strings | select(length > 0)' <<<"$environment" || fail "Missing $1"; }
[[ "$(value FOUNDRY_SCENARIO_LANE_ID)" == 00a-foundry-core ]] || fail 'Environment belongs to another lane.'
[[ "$(value AZURE_MANAGED_COMPUTE_ENABLED)" == true ]] || fail 'Managed Compute profile is not enabled in this environment.'

subscription=$(value AZURE_SUBSCRIPTION_ID)
group=$(value AZURE_RESOURCE_GROUP)
account=$(value AZURE_AI_ACCOUNT_ID)
deployment=$(value AZURE_MANAGED_COMPUTE_DEPLOYMENT_ID)
name=$(value AZURE_MANAGED_COMPUTE_DEPLOYMENT_NAME)
[[ "$account" == "/subscriptions/$subscription/resourceGroups/$group/providers/Microsoft.CognitiveServices/accounts/$(value AZURE_AI_ACCOUNT_NAME)" ]] \
  || fail 'Account output is outside the lane resource group.'
[[ "$deployment" == "$account/managedComputeDeployments/$name" ]] || fail 'Deployment output does not belong to the lane account.'

arm_get() { az rest --subscription "$subscription" --method get --url "https://management.azure.com${1}?api-version=${2}" --output json; }
arm_get "$account" 2026-05-01 \
  | jq -e '.properties.provisioningState == "Succeeded" and .properties.disableLocalAuth == true and .properties.publicNetworkAccess == "Enabled"' >/dev/null \
  || fail 'Foundry account is not a succeeded public, Entra-only account.'
arm_get "$deployment" 2026-05-15-preview \
  | jq -e --arg model "$(value AZURE_MANAGED_COMPUTE_MODEL_ID)" --arg template "$(value AZURE_MANAGED_COMPUTE_DEPLOYMENT_TEMPLATE_ID)" \
      --arg accelerator "$(value AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE)" --argjson capacity "$(value AZURE_MANAGED_COMPUTE_INSTANCE_COUNT)" \
      '.properties.provisioningState == "Succeeded" and .sku.name == "GlobalManagedCompute" and .sku.capacity == $capacity
       and .properties.model == $model and .properties.deploymentTemplate == $template and .properties.acceleratorType == $accelerator' >/dev/null \
  || fail 'Managed Compute deployment does not match the requested model, template, accelerator and capacity.'
printf '[PASS] Live: %s is Succeeded on %s x%s.\n' "$name" "$(value AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE)" "$(value AZURE_MANAGED_COMPUTE_INSTANCE_COUNT)"

[[ "$mode" == --e2e ]] || exit 0
python3 -c 'import openai, azure.identity' 2>/dev/null || fail 'Install scenarios/00-models/app/requirements.txt first.'
report=$(cd "$app_root" && python3 managed_compute_model.py --environment "$TEST_AZD_ENV" --compare --json --max-tokens 1024)
jq -e --arg name "$name" '.deployment == $name and (.results | length == 2) and all(.results[]; (.text | length > 0) and .latency_seconds > 0)' <<<"$report" >/dev/null \
  || fail 'Managed Compute and baseline did not both return answer text.'
printf '[PASS] E2E: both deployments answered through the same endpoint and client code.\n'
jq -r '.results[] | "  \(.deployment): \(.latency_seconds)s, completion_tokens=\(.completion_tokens)"' <<<"$report"
