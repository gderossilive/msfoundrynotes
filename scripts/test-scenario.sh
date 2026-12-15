#!/usr/bin/env bash

set -Eeuo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  printf 'Usage: %s <scenario-root> [--static|--live|--e2e]\n' "$0" >&2
  exit 2
fi

scenario_root=$(cd "$1" && pwd)
repo_root=$(cd "$scenario_root" && while [[ ! -f scripts/scenario-metadata.sh ]]; do cd ..; done && pwd)
source "$repo_root/scripts/security-checks.sh"
source "$repo_root/scripts/scenario-metadata.sh"
resolve_scenario_lane "$repo_root" "${scenario_root#"$repo_root/scenarios/"}"
scenario=$(basename "$scenario_root")
layer_id="$SCENARIO_LAYER_ID"
lane_id="$SCENARIO_LANE_ID"
level_root="$SCENARIO_LEVEL_DIR"
mode="${2:---static}"
environment_name="${TEST_AZD_ENV:-}"
pass_count=0

pass() {
  printf '[PASS] %s\n' "$1"
  pass_count=$((pass_count + 1))
}

fail() {
  printf '[FAIL] %s\n' "$1" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || fail "Required command is missing: $1"
}

get_env_value() {
  local value
  if ! value=$(cd "$scenario_root" && AZURE_DEV_USER_AGENT=microsoft_foundry_skill azd env get-value "$1" \
    --environment "$environment_name" 2>/dev/null); then
    value=''
  fi
  printf '%s' "$value"
}

assert_value() {
  local label="$1"
  local expected="$2"
  local actual="$3"
  [[ "${actual,,}" == "${expected,,}" ]] || fail "$label: expected $expected, got ${actual:-<empty>}"
  pass "$label"
}

check_private_endpoint() {
  local label="$1"
  local resource_id="$2"
  local statuses
  statuses=$(az network private-endpoint-connection list \
    --id "$resource_id" \
    --query '[].properties.privateLinkServiceConnectionState.status' \
    -o tsv 2>/dev/null || true)
  [[ -n "$statuses" ]] || fail "$label: no private endpoint connection found"
  local invalid
  invalid=$(printf '%s\n' "$statuses" | awk 'NF && tolower($0) != "approved" { count++ } END { print count + 0 }')
  [[ "$invalid" == "0" ]] || fail "$label: connection is not Approved ($statuses)"
  pass "$label: Approved"
}

run_static() {
  require_command az
  local required_file
  for required_file in \
    "$scenario_root/azure.yaml" \
    "$scenario_root/README.md" \
    "$scenario_root/infra/main.bicep" \
    "$scenario_root/infra/main.bicepparam" \
    "$level_root/app/README.md"
  do
    [[ -f "$required_file" ]] || fail "Missing required file: $required_file"
  done
  pass "required scenario files"

  az bicep build --file "$scenario_root/infra/main.bicep" --stdout >/dev/null
  pass "Bicep build"

  if [[ "$lane_id" == 00a-foundry-core ]]; then
    check_core_public_static
  fi

  if [[ "$lane_id" == 00b-foundry-core || "$lane_id" == 00c-foundry-core ]]; then
    check_core_private_static
  fi

  if [[ "$lane_id" == 01c-basic-setup ]]; then
    check_private_security_static
  fi

  grep -q 'path: ./infra' "$scenario_root/azure.yaml" || fail 'azure.yaml does not point to ./infra'
  grep -q 'module: main' "$scenario_root/azure.yaml" || fail 'azure.yaml does not select main'
  pass "azd scenario contract"

  if grep -R -n 'scenarios/' "$scenario_root/infra" >/dev/null 2>&1; then
    fail 'Scenario infrastructure references another scenario'
  fi
  pass "deployment independence"

  # Scenario blog articles are editorial content: this repository does not store them.
}

check_core_public_static() {
  require_command jq
  local app_file
  for app_file in \
    "$level_root/app/chat_completions.py" \
    "$level_root/app/requirements.txt" \
    "$level_root/app/test_chat_completions.py"
  do
    [[ -f "$app_file" ]] || fail "Missing 00a-foundry-core application file: $app_file"
  done
  pass '00a-foundry-core application files'

  local template
  template=$(az bicep build --file "$scenario_root/infra/main.bicep" --stdout)
  jq -e '
    (.parameters.deployerPrincipalId.type == "string") and
    (.parameters.deployerPrincipalId.minLength == 36) and
    (.parameters.deployerPrincipalId.maxLength == 36) and
    ([.resources[] | select(.type == "Microsoft.Authorization/roleAssignments") |
      select(.properties.principalType == "User" and
             (.properties.roleDefinitionId | contains("5e0bd9bd-7b93-4f28-af87-19fc36ad61bd")) and
             (.scope | contains("Microsoft.CognitiveServices/accounts")) and
             (.dependsOn | length == 1))] | length == 1)
  ' <<<"$template" >/dev/null || fail '00a-foundry-core deployer model inference role contract'
  pass '00a-foundry-core deployer model inference role contract'

  jq -e '
    ([.resources[] | select(.type == "Microsoft.Authorization/roleAssignments") |
      select(.properties.principalType == "User" and
             (.properties.roleDefinitionId | contains("c883944f-8b7b-4483-af10-35834be79c4a")) and
             (.scope | contains("Microsoft.CognitiveServices/accounts/projects")))] | length == 1)
  ' <<<"$template" >/dev/null || fail '00a-foundry-core deployer Foundry fine-tuning role contract'
  pass '00a-foundry-core deployer Foundry fine-tuning role contract'
}

check_core_private_static() {
  require_command jq
  local template
  template=$(az bicep build --file "$scenario_root/infra/main.bicep" --stdout)
  jq -e '
    [.. | objects | select(.type? == "Microsoft.CognitiveServices/accounts")] as $accounts |
    ($accounts | length == 1) and
    ([.. | objects | select(has("parameters")) |
      .parameters.userAssignedIdentityResourceId? | select(. != null) | .defaultValue] == [""]) and
    ([.. | objects | select(.type? == "Microsoft.Resources/deployments") |
      select(.properties.parameters.publicNetworkAccess.value? == "Disabled" and
             .properties.parameters.disableLocalAuth.value? == true)] | length == 1) and
    ([.. | objects | select(.type? == "Microsoft.Network/virtualNetworks")] | length == 1) and
    ([.. | objects | select(.type? == "Microsoft.Network/privateEndpoints") |
      select(.properties.privateLinkServiceConnections[0].properties.groupIds == ["account"])] | length == 1) and
    ([.. | objects | select(.type? == "Microsoft.Network/privateEndpoints/privateDnsZoneGroups") |
      .properties.privateDnsZoneConfigs | length] == [3]) and
    ([.. | objects | select(.type? == "Microsoft.Network/privateDnsZones/virtualNetworkLinks") |
      .properties.registrationEnabled] == [false]) and
    ([.. | objects | select(.foundryZoneNames? == [
      "privatelink.cognitiveservices.azure.com", "privatelink.openai.azure.com",
      "privatelink.services.ai.azure.com"])] | length == 1) and
    ([.. | objects | .type? // empty | select(test("capabilityHosts|Microsoft.App/"))] | length == 0) and
    ([.. | objects | select(has("delegations"))] | length == 0)
  ' <<<"$template" >/dev/null || fail 'Core private resource and security contract'
  pass 'Core private resource and security contract'

  if [[ "$lane_id" == 00b-foundry-core ]]; then
    jq -e '
      ([.. | objects | select(.type? == "Microsoft.Resources/deployments") |
        .properties.parameters.enableManagedNetwork.value? | select(. == true)] | length == 1) and
      ([.. | objects | select(.type? == "Microsoft.CognitiveServices/accounts/managedNetworks") |
        select(.apiVersion == "2026-05-15-preview") |
        .properties.managedNetwork |
        select(.isolationMode == "AllowInternetOutbound" and .managedNetworkKind == "V2" and
               .outboundRules.foundry.type == "PrivateEndpoint" and
               .outboundRules.foundry.destination.subresourceTarget == "account")] | length == 1) and
      ([.. | objects | select(.type? == "Microsoft.Authorization/roleAssignments") |
        select(.scope | contains("Microsoft.CognitiveServices/accounts"))] | length == 1)
    ' <<<"$template" >/dev/null || fail 'Core managed network and account-scoped approver contract'
    pass 'Core managed network and account-scoped approver contract'
    return
  fi

  jq -e '
    ([.. | objects | select(has("parameters")) |
      .parameters.enableManagedNetwork? | select(has("defaultValue")) | .defaultValue] == [false, false]) and
    ([.. | objects | select(.type? == "Microsoft.Resources/deployments") |
      .properties.parameters.enableManagedNetwork.value? | select(. == true)] | length == 0) and
    ([.. | objects | select(.type? == "Microsoft.CognitiveServices/accounts/managedNetworks")] | length == 0)
  ' <<<"$template" >/dev/null || fail '00c-foundry-core must not configure agent network injection or a managed network'
  pass '00c-foundry-core has no agent network injection or managed network'

  local policy_template shared_policy_template
  policy_template=$(az bicep build --file "$scenario_root/infra/apim-policy.bicep" --stdout)
  shared_policy_template=$(az bicep build --file "$repo_root/modules/apim/foundry-chat-policy/main.bicep" --stdout)
  jq -e '
    ([.. | objects | select(.type? == "Microsoft.ApiManagement/service" and .sku.name == "Developer")] | length == 1) and
    ([.. | objects | select(.type? == "Microsoft.ApiManagement/service") |
      select(.properties.virtualNetworkType == "External" and
             .properties.virtualNetworkConfiguration.subnetResourceId != null)] | length == 1) and
    ([.. | objects | select(.type? == "Microsoft.Network/virtualNetworks/subnets") |
      select((.properties.delegations | not) and .properties.networkSecurityGroup.id != null)] | length == 1) and
    ([.. | objects | select(.type? == "Microsoft.ApiManagement/service/apis") |
      select(.properties.displayName == "Foundry Chat Completions" and
             .properties.path == "openai/v1" and .properties.subscriptionRequired == false)] | length == 1) and
    ([.. | objects | select(.type? == "Microsoft.ApiManagement/service/apis/policies")] | length == 0) and
    ([.. | objects | select(.type? == "Microsoft.Authorization/roleAssignments") |
      select(.properties.principalType == "ServicePrincipal" and
             (.properties.roleDefinitionId | contains("5e0bd9bd-7b93-4f28-af87-19fc36ad61bd")))] | length == 1)
  ' <<<"$template" >/dev/null || fail '00c-foundry-core API Management Developer gateway contract'
  jq -e '
    ([.. | objects | select(.type? == "Microsoft.ApiManagement/service/apis/policies")] | length == 1) and
    ([.. | objects | select(.type? == "Microsoft.ApiManagement/service/apis/policies") |
      select(.properties.value | contains("policyContent") and contains("policyXml"))] | length == 1) and
    (.resources.policyContent.type == "Microsoft.Resources/deployments") and
    (.resources.policyContent.properties.parameters | has("allowedPrincipalIds") and
      has("tokensPerMinute") and has("enableUsageMetrics"))
  ' <<<"$policy_template" >/dev/null || fail '00c-foundry-core policy must be rendered by the shared Foundry chat policy module'
  jq -e '
    (.variables.policy | contains("validate-azure-ad-token") and
      contains("authentication-managed-identity") and
      contains("CALLER_AUTHORIZATION_PLACEHOLDER")) and
    (.variables.callerAuthorizationPolicy | contains("ALLOWED_PRINCIPAL_IDS_PLACEHOLDER") and
      contains("<set-status code=\"403\"")) and
    (.outputs.policyXml.type == "string")
  ' <<<"$shared_policy_template" >/dev/null || fail '00c-foundry-core separate API Management policy contract'
  pass '00c-foundry-core API Management policy contract'

  local candidate
  for candidate in 0 600 10000000; do
    validate_apim_tokens_per_minute "$candidate" || fail 'Valid token budget was rejected'
  done
  for candidate in '' -1 10000001 1.5 abc '600 1' '123456789'; do
    if validate_apim_tokens_per_minute "$candidate"; then
      fail 'Invalid token budget was accepted'
    fi
  done
  jq -e '
    .parameters.tokensPerMinute.defaultValue == 0 and
    (.variables.tokenLimitPolicy | contains("tokensPerMinute") and contains("tokenLimitTemplate")) and
    (.variables.tokenLimitTemplate |
      contains("<llm-token-limit") and
      contains("context.Variables[\"caller-object-id\"]") and
      (contains("context.Request.Headers") | not) and
      (contains("context.Request.IpAddress") | not) and
      contains("estimate-prompt-tokens=\"false\"") and
      contains("x-foundrylab-remaining-tokens")) and
    (.variables.policy |
      (index("CALLER_AUTHORIZATION_PLACEHOLDER") < index("TOKEN_LIMIT_PLACEHOLDER")) and
      (index("TOKEN_LIMIT_PLACEHOLDER") < index("<authentication-managed-identity")))
  ' <<<"$shared_policy_template" >/dev/null || fail '00c-foundry-core token limit must be opt-in, caller-keyed and ordered after authorization'
  pass '00c-foundry-core opt-in per-caller token limit contract'

  jq -e '
    .parameters.enableUsageMetrics.defaultValue == false and
    (.variables.usageMetricPolicy | contains("enableUsageMetrics")) and
    (.variables.usageMetricTemplate |
      contains("<llm-emit-token-metric") and
      contains("context.Variables[\"caller-object-id\"]") and
      (contains("context.Request.Headers") | not) and
      (contains("context.Request.IpAddress") | not) and
      ([match("<dimension"; "g")] | length) == 1) and
    (.variables.policy |
      (index("TOKEN_LIMIT_PLACEHOLDER") < index("USAGE_METRIC_PLACEHOLDER")) and
      (index("USAGE_METRIC_PLACEHOLDER") < index("<authentication-managed-identity")))
  ' <<<"$shared_policy_template" >/dev/null || fail '00c-foundry-core usage metrics must be opt-in, caller-keyed and ordered after authorization'
  jq -e '
    ([.. | objects | select(.type? == "Microsoft.Resources/deployments" and
      (.condition? // "" | contains("enableUsageMetrics")))] | length == 1)
  ' <<<"$policy_template" >/dev/null || fail '00c-foundry-core monitoring resources must be deployed only when usage metrics are enabled'

  local usage_template
  usage_template=$(az bicep build --file "$repo_root/modules/apim/foundry-usage-metrics/main.bicep" --stdout)
  jq -e '
    ([.. | objects | select(.type? == "Microsoft.Insights/components" and
      .properties.DisableLocalAuth == true and .properties.WorkspaceResourceId != null)] | length == 1) and
    (.variables.monitoringMetricsPublisherRoleId == "3913510d-42f4-4e42-8a64-420c390055eb") and
    ([.. | objects | select(.type? == "Microsoft.Authorization/roleAssignments" and
      .properties.principalType == "ServicePrincipal" and
      (.properties.roleDefinitionId | contains("monitoringMetricsPublisherRoleId")))] | length == 1) and
    ([.. | objects | select(.type? == "Microsoft.ApiManagement/service/loggers" and
      .properties.loggerType == "applicationInsights" and
      .properties.credentials.identityClientId == "systemAssigned")] | length == 1) and
    ([.. | objects | select(.type? == "Microsoft.ApiManagement/service/apis/diagnostics" and
      .properties.metrics == true and
      (.properties | has("request") | not) and (.properties | has("response") | not))] | length == 1) and
    ([.. | objects | select(.type? == "Microsoft.OperationalInsights/workspaces" and
      .properties.retentionInDays == 30)] | length == 1)
  ' <<<"$usage_template" >/dev/null || fail '00c-foundry-core usage metrics resources must use Entra ingestion and never log bodies'
  pass '00c-foundry-core opt-in usage metrics contract'
}

run_live() {
  require_command az
  require_command azd
  [[ -n "$environment_name" ]] || fail 'TEST_AZD_ENV is required for live and e2e checks'

  local resource_group account project model principal
  resource_group=$(get_env_value AZURE_RESOURCE_GROUP)
  account=$(get_env_value AZURE_AI_ACCOUNT_NAME)
  project=$(get_env_value AZURE_AI_PROJECT_NAME)
  model=$(get_env_value AZURE_AI_MODEL_DEPLOYMENT_NAME)
  principal=$(get_env_value AZURE_AI_PROJECT_PRINCIPAL_ID)
  [[ -n "$resource_group" && -n "$account" && -n "$project" && -n "$model" ]] \
    || fail "azd environment '$environment_name' is missing Foundry outputs"

  local group_state
  group_state=$(az group show --name "$resource_group" --query properties.provisioningState -o tsv 2>/dev/null || true)
  [[ -n "$group_state" ]] || fail "resource group '$resource_group' was not found for azd environment '$environment_name'"
  assert_value "resource group" "Succeeded" "$group_state"

  local account_id project_id deployment_id
  account_id=$(get_env_value AZURE_AI_ACCOUNT_ID)
  project_id=$(get_env_value AZURE_AI_PROJECT_ID)
  local account_check project_check
  account_check=$(az rest --method get \
    --url "https://management.azure.com${account_id}?api-version=2025-04-01-preview" \
    --query id -o tsv 2>/dev/null || true)
  project_check=$(az rest --method get \
    --url "https://management.azure.com${project_id}?api-version=2025-04-01-preview" \
    --query id -o tsv 2>/dev/null || true)
  deployment_id=$(az rest --method get \
    --url "https://management.azure.com${account_id}/deployments/${model}?api-version=2025-04-01-preview" \
    --query id -o tsv 2>/dev/null || true)
  [[ -n "$account_id" ]] || fail 'Foundry account output is missing'
  [[ -n "$project_id" ]] || fail 'Foundry project output is missing'
  [[ -n "$account_check" ]] || fail "Foundry account '$account' was not found"
  [[ -n "$project_check" ]] || fail "Foundry project '$project' was not found"
  [[ -n "$deployment_id" ]] || fail "Model deployment '$model' is missing"
  pass "Foundry account, project and model"

  local account_pna account_local_auth
  account_pna=$(az cognitiveservices account show --name "$account" --resource-group "$resource_group" --query properties.publicNetworkAccess -o tsv)
  account_local_auth=$(az cognitiveservices account show --name "$account" --resource-group "$resource_group" --query properties.disableLocalAuth -o tsv)

  case "$lane_id" in
    00a-foundry-core|01a-basic-setup)
      assert_value "Foundry public network access" "Enabled" "$account_pna"
      assert_value "Foundry local auth" "true" "$account_local_auth"
      ;;
    01a-standard-setup)
      assert_value "Foundry public network access" "Enabled" "$account_pna"
      assert_value "Foundry local auth" "true" "$account_local_auth"
      ;;
    01a-standard-setup-uami|04a-standard-setup-apim|02a-standard-setup-tools)
      assert_value "Foundry public network access" "Enabled" "$account_pna"
      assert_value "Foundry local auth" "true" "$account_local_auth"
      ;;
    00b-foundry-core|00c-foundry-core|01c-basic-setup)
      assert_value "Foundry public network access" "Disabled" "$account_pna"
      assert_value "Foundry local auth" "true" "$account_local_auth"
      ;;
    *)
      fail "No generic live profile exists for lane $lane_id"
      ;;
  esac

  local capability_host
  capability_host=$(get_env_value AZURE_AI_CAPABILITY_HOST_ID)
  if [[ -n "$capability_host" ]]; then
    local host_state
    host_state=$(az rest --method get \
      --url "https://management.azure.com${capability_host}?api-version=2025-04-01-preview" \
      --query properties.provisioningState -o tsv)
    assert_value "capability host state" "Succeeded" "$host_state"
  elif [[ "$lane_id" == 01a-basic-setup || "$lane_id" == 01a-standard-setup || "$lane_id" == 01a-standard-setup-uami || "$lane_id" == 04a-standard-setup-apim || "$lane_id" == 02a-standard-setup-tools ]]; then
    fail "Lane $lane_id must expose a capability host"
  else
    pass "no capability host required"
  fi

  if [[ "$layer_id" != 00 ]]; then
    check_prompt_agent "$account" "$project"
  fi

  case "$lane_id" in
    00b-foundry-core|00c-foundry-core)
      check_private_endpoint 'Foundry private endpoint' "$account_id"
      local endpoint_id endpoint_state dns_count account_identity project_identity
      endpoint_id=$(get_env_value AZURE_AI_PRIVATE_ENDPOINT_ID)
      [[ -n "$endpoint_id" ]] || fail 'Core private endpoint output is missing'
      endpoint_state=$(az rest --method get --url "https://management.azure.com${endpoint_id}?api-version=2024-05-01" \
        --query properties.provisioningState -o tsv)
      assert_value 'Core private endpoint state' 'Succeeded' "$endpoint_state"
      dns_count=$(az rest --method get --url "https://management.azure.com${endpoint_id}/privateDnsZoneGroups?api-version=2024-05-01" \
        --query 'length(value[0].properties.privateDnsZoneConfigs)' -o tsv)
      assert_value 'Core private DNS zone count' '3' "$dns_count"
      account_identity=$(az rest --method get --url "https://management.azure.com${account_id}?api-version=2025-04-01-preview" \
        --query identity.type -o tsv)
      project_identity=$(az rest --method get --url "https://management.azure.com${project_id}?api-version=2025-04-01-preview" \
        --query identity.type -o tsv)
      assert_value 'Core account identity' 'SystemAssigned' "$account_identity"
      assert_value 'Core project identity' 'SystemAssigned' "$project_identity"
      if [[ "$lane_id" == 00b-foundry-core ]]; then
        local managed_network_id isolation_mode managed_injection outbound_target
        managed_network_id=$(get_env_value AZURE_AI_MANAGED_NETWORK_ID)
        [[ -n "$managed_network_id" ]] || fail 'Core managed network output is missing'
        isolation_mode=$(az rest --method get --url "https://management.azure.com${managed_network_id}?api-version=2026-05-15-preview" \
          --query properties.managedNetwork.isolationMode -o tsv)
        assert_value 'Core managed isolation mode' 'AllowInternetOutbound' "$isolation_mode"
        managed_injection=$(az rest --method get --url "https://management.azure.com${account_id}?api-version=2026-05-01" \
          --query 'properties.networkInjections[0].useMicrosoftManagedNetwork' -o tsv)
        assert_value 'Core managed network injection' 'true' "$managed_injection"
        outbound_target=$(az rest --method get --url "https://management.azure.com${managed_network_id}?api-version=2026-05-15-preview" \
          --query properties.managedNetwork.outboundRules.foundry.destination.serviceResourceId -o tsv)
        assert_value 'Core managed private endpoint target' "$account_id" "$outbound_target"
      else
        local apim_id apim_name apim_principal apim_subnet_id apim_state apim_sku apim_network_type
        apim_id=$(get_env_value AZURE_APIM_ID)
        apim_name=$(get_env_value AZURE_APIM_NAME)
        apim_principal=$(get_env_value AZURE_APIM_PRINCIPAL_ID)
        apim_subnet_id=$(get_env_value AZURE_APIM_SUBNET_ID)
        [[ -n "$apim_id" && -n "$apim_name" && -n "$apim_principal" && -n "$apim_subnet_id" ]] \
          || fail '00c-foundry-core API Management outputs are missing'
        apim_state=$(az rest --method get --url "https://management.azure.com${apim_id}?api-version=2024-05-01" \
          --query properties.provisioningState -o tsv)
        apim_sku=$(az rest --method get --url "https://management.azure.com${apim_id}?api-version=2024-05-01" \
          --query sku.name -o tsv)
        apim_network_type=$(az rest --method get --url "https://management.azure.com${apim_id}?api-version=2024-05-01" \
          --query properties.virtualNetworkType -o tsv)
        assert_value '00c-foundry-core API Management provisioning state' 'Succeeded' "$apim_state"
        assert_value '00c-foundry-core API Management SKU' 'Developer' "$apim_sku"
        assert_value '00c-foundry-core API Management network mode' 'External' "$apim_network_type"
        local apim_delegation apim_nsg apim_role chat_api
        apim_delegation=$(az network vnet subnet show --ids "$apim_subnet_id" --query 'length(delegations)' -o tsv)
        apim_nsg=$(az network vnet subnet show --ids "$apim_subnet_id" --query networkSecurityGroup.id -o tsv)
        apim_role=$(az role assignment list --scope "$account_id" --assignee "$apim_principal" \
          --query "[?roleDefinitionName=='Cognitive Services OpenAI User'] | length(@)" -o tsv)
        chat_api=$(az rest --method get --url "https://management.azure.com${apim_id}/apis/foundry-chat-completions?api-version=2024-05-01" \
          --query properties.path -o tsv)
        assert_value '00c-foundry-core API Management subnet delegations' '0' "$apim_delegation"
        [[ -n "$apim_nsg" ]] || fail '00c-foundry-core API Management subnet is missing its NSG'
        pass '00c-foundry-core API Management subnet NSG'
        [[ "$apim_role" -ge 1 ]] || fail '00c-foundry-core API Management is missing Cognitive Services OpenAI User'
        pass '00c-foundry-core API Management backend RBAC'
        assert_value '00c-foundry-core API Management Chat API' 'openai/v1' "$chat_api"
      fi
      ;;
    01a-standard-setup|01a-standard-setup-uami|04a-standard-setup-apim|02a-standard-setup-tools)
      check_standard_public "$resource_group" "$project" "$principal"
      ;;
    01c-basic-setup)
      check_private_basic "$resource_group" "$account_id"
      check_private_security_live
      ;;
  esac
}

check_prompt_agent() {
  local account="$1"
  local project="$2"
  local agent_name agent_version expected_name agent
  agent_name=$(get_env_value AZURE_AI_AGENT_NAME)
  agent_version=$(get_env_value AZURE_AI_AGENT_VERSION)
  expected_name=$(jq -r '.name' "$level_root/app/agent.json")
  assert_value "Foundry prompt agent name" "$expected_name" "$agent_name"
  [[ "$agent_version" =~ ^[0-9]+$ ]] || fail 'Foundry prompt agent version is missing or invalid'
  agent=$(az rest --method get --resource https://ai.azure.com \
    --url "https://${account}.services.ai.azure.com/api/projects/${project}/agents/${agent_name}/versions/${agent_version}?api-version=v1" \
    --query name -o tsv 2>/dev/null || true)
  assert_value "Foundry prompt agent version" "$agent_name" "$agent"
}

check_standard_public() {
  local resource_group="$1"
  local project="$2"
  local principal="$3"
  local storage search cosmos capability_host
  storage=$(get_env_value AZURE_STORAGE_ACCOUNT_NAME)
  search=$(get_env_value AZURE_SEARCH_SERVICE_NAME)
  cosmos=$(get_env_value AZURE_COSMOS_ACCOUNT_NAME)
  capability_host=$(get_env_value AZURE_AI_CAPABILITY_HOST_ID)
  [[ -n "$storage" && -n "$search" && -n "$cosmos" ]] || fail 'Standard Agent outputs are missing'

  assert_value "Storage public network access" "Enabled" "$(az storage account show --name "$storage" --resource-group "$resource_group" --query publicNetworkAccess -o tsv)"
  assert_value "Search public network access" "enabled" "$(az search service show --name "$search" --resource-group "$resource_group" --query publicNetworkAccess -o tsv)"
  assert_value "Cosmos public network access" "Enabled" "$(az cosmosdb show --name "$cosmos" --resource-group "$resource_group" --query publicNetworkAccess -o tsv)"

  local vector storage_connection thread
  vector=$(az rest --method get --url "https://management.azure.com${capability_host}?api-version=2025-04-01-preview" --query 'properties.vectorStoreConnections[0]' -o tsv)
  storage_connection=$(az rest --method get --url "https://management.azure.com${capability_host}?api-version=2025-04-01-preview" --query 'properties.storageConnections[0]' -o tsv)
  thread=$(az rest --method get --url "https://management.azure.com${capability_host}?api-version=2025-04-01-preview" --query 'properties.threadStorageConnections[0]' -o tsv)
  assert_value "public vector store connection" "$search" "$vector"
  assert_value "public storage connection" "$storage" "$storage_connection"
  assert_value "public thread storage connection" "$cosmos" "$thread"

  local scope role count
  for scope in \
    "$(get_env_value AZURE_STORAGE_ACCOUNT_ID)|Storage Blob Data Contributor" \
    "$(get_env_value AZURE_SEARCH_SERVICE_ID)|Search Index Data Contributor" \
    "$(get_env_value AZURE_COSMOS_ACCOUNT_ID)|Cosmos DB Operator"
  do
    role="${scope#*|}"
    scope="${scope%%|*}"
    count=$(az role assignment list --scope "$scope" --assignee "$principal" --query "[?roleDefinitionName=='$role'] | length(@)" -o tsv)
    [[ "$count" -ge 1 ]] || fail "Missing RBAC role '$role'"
    pass "RBAC $role"
  done
}

check_private_basic() {
  local resource_group="$1"
  local account_id="$2"
  local agent_subnet_id private_endpoint_id delegation_count
  agent_subnet_id=$(get_env_value AZURE_AGENT_SUBNET_ID)
  private_endpoint_id=$(get_env_value AZURE_AI_PRIVATE_ENDPOINT_ID)
  delegation_count=$(az network vnet subnet show --ids "$agent_subnet_id" --query "length(delegations[?serviceName=='Microsoft.App/environments'])" -o tsv)
  [[ "$delegation_count" -ge 1 ]] || fail 'Private Basic Agent subnet is not delegated to Microsoft.App/environments'
  pass "private agent subnet delegation"
  check_private_endpoint "Foundry private endpoint" "$account_id"
  [[ -n "$private_endpoint_id" ]] || fail 'Foundry private endpoint output is missing'
  pass "Foundry private endpoint output"
}

e2e_tunnel_log=''
e2e_tunnel_pid=''

cleanup_e2e_tunnel() {
  if [[ -n "${e2e_tunnel_pid:-}" ]] && kill -0 "$e2e_tunnel_pid" 2>/dev/null; then
    kill -TERM -- "-$e2e_tunnel_pid" 2>/dev/null || kill "$e2e_tunnel_pid" 2>/dev/null || true
    wait "$e2e_tunnel_pid" 2>/dev/null || true
  fi
  [[ -z "${e2e_tunnel_log:-}" ]] || rm -f "$e2e_tunnel_log"
  e2e_tunnel_pid=''
  e2e_tunnel_log=''
}

run_e2e() {
  [[ "$lane_id" == 01c-basic-setup ]] || fail "Generic e2e mode is supported for private lane 01c-basic-setup only; later lanes have their own suites"
  require_command az
  require_command ssh
  require_command setsid
  local resource_group bastion_id vm_id account model key_path port
  resource_group=$(get_env_value AZURE_RESOURCE_GROUP)
  bastion_id=$(get_env_value AZURE_BASTION_ID)
  vm_id=$(get_env_value AZURE_JUMPBOX_VM_ID)
  account=$(get_env_value AZURE_AI_ACCOUNT_NAME)
  model=$(get_env_value AZURE_AI_MODEL_DEPLOYMENT_NAME)
  key_path="${JUMPBOX_SSH_KEY_PATH:-$HOME/.ssh/foundrylab-jumpbox-recovery}"
  port="${TEST_TUNNEL_PORT:-50026}"
  [[ -f "$key_path" ]] || fail "SSH private key not found: $key_path"
  [[ -n "$bastion_id" && -n "$vm_id" ]] || fail 'Jumpbox outputs are missing'
  if command -v lsof >/dev/null 2>&1 && lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
    fail "Local tunnel port $port is already in use; set TEST_TUNNEL_PORT to a free port"
  fi

  e2e_tunnel_log=$(mktemp)
  trap cleanup_e2e_tunnel EXIT
  setsid az network bastion tunnel --resource-group "$resource_group" --name "${bastion_id##*/}" \
    --target-resource-id "$vm_id" --resource-port 22 --port "$port" >"$e2e_tunnel_log" 2>&1 &
  e2e_tunnel_pid=$!

  local attempt
  for attempt in $(seq 1 30); do
    grep -q 'Tunnel is ready' "$e2e_tunnel_log" && break
    kill -0 "$e2e_tunnel_pid" 2>/dev/null || { cat "$e2e_tunnel_log" >&2; fail 'Bastion tunnel exited'; }
    IFS= read -r -t 1 _ < <(tail -n 0 -f "$e2e_tunnel_log") || true
  done
  grep -q 'Tunnel is ready' "$e2e_tunnel_log" || { cat "$e2e_tunnel_log" >&2; fail 'Bastion tunnel did not become ready'; }

  ssh -i "$key_path" -p "$port" -o StrictHostKeyChecking=yes -o BatchMode=yes -o IdentitiesOnly=yes \
    -o "HostKeyAlias=$vm_id" -o "UserKnownHostsFile=${JUMPBOX_SSH_KNOWN_HOSTS:-$HOME/.ssh/known_hosts}" \
    -o ConnectTimeout=10 azureuser@127.0.0.1 "ACCOUNT=$account MODEL=$model bash -s" <<'REMOTE'
set -Eeuo pipefail
ip=$(getent ahostsv4 "$ACCOUNT.openai.azure.com" | awk 'NR==1 {print $1}')
case "$ip" in 10.*|192.168.*|172.16.*|172.17.*|172.18.*|172.19.*|172.2[0-9].*|172.3[0-1].*) ;; *) exit 1 ;; esac
TOKEN=$(curl -fsS -H Metadata:true 'http://169.254.169.254/metadata/identity/oauth2/token?api-version=2019-08-01&resource=https%3A%2F%2Fcognitiveservices.azure.com%2F' | sed -n 's/.*"access_token":"\([^"]*\).*/\1/p')
test -n "$TOKEN"
response=$(curl -fsS "https://$ACCOUNT.openai.azure.com/openai/deployments/$MODEL/chat/completions?api-version=2025-04-01-preview" -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d '{"messages":[{"role":"user","content":"Reply with exactly OK."}],"max_completion_tokens":128}')
grep -q '"object":"chat.completion"' <<<"$response"
grep -q '"content":"OK"' <<<"$response"
REMOTE
  pass 'private DNS, IMDS token and model invocation'
  cleanup_e2e_tunnel
  trap - EXIT
}

case "$mode" in
  --static) run_static ;;
  --live) run_static; run_live ;;
  --e2e) run_static; run_live; run_e2e ;;
  --help|-h) printf 'Usage: %s <scenario-root> [--static|--live|--e2e]\n' "$0" ;;
  *) printf 'Unknown mode: %s\n' "$mode" >&2; exit 2 ;;
esac

printf 'Completed %d checks for %s in %s mode.\n' "$pass_count" "$scenario" "$mode"
