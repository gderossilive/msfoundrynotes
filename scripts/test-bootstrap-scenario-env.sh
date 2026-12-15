#!/usr/bin/env bash

set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT

pass_count=0

pass() {
  printf '[PASS] %s\n' "$1"
  pass_count=$((pass_count + 1))
}

expect_failure() {
  local expected="$1"
  shift
  local output

  if output=$("$@" 2>&1); then
    printf '[FAIL] Expected command to fail: %s\n' "$*" >&2
    exit 1
  fi
  [[ "$output" == *"$expected"* ]] || {
    printf '[FAIL] Expected %q in output: %s\n' "$expected" "$output" >&2
    exit 1
  }
  pass "$expected"
}

make_test_repo() {
  mkdir -p "$test_root/scripts" "$test_root/bin" "$test_root/scenarios/01-agents/basic-setup/01a-basic-setup"
  cp "$repo_root/scripts/bootstrap-scenario-env.sh" "$repo_root/scripts/scenario-metadata.sh" "$repo_root/scripts/security-checks.sh" "$test_root/scripts/"
  : >"$test_root/scenarios/01-agents/basic-setup/01a-basic-setup/azure.yaml"
  cat >"$test_root/.env" <<'EOF'
AZURE_TENANT_ID=11111111-1111-1111-1111-111111111111
AZURE_SUBSCRIPTION_ID=22222222-2222-2222-2222-222222222222
AZURE_LOCATION=italynorth
AZURE_ENV_NAME=test
AZURE_DEFAULT_MODEL=gpt-5-mini
AZURE_DEFAULT_MODEL_VERSION=2025-08-07
AZURE_ENABLE_JUMPBOX=false
EOF
  cat >"$test_root/bin/azd" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

printf '%s\n' "$*" >>"$MOCK_AZD_LOG"
case "$1 ${2:-}" in
  'env select'|'env new'|'env set')
    exit 0
    ;;
  'env get-value')
    variable_name="$3"
    if [[ "$variable_name" == AZURE_RESOURCE_GROUP_TOKEN ]]; then
      printf 'a1b2c3d4\n'
    elif [[ "$variable_name" == "${MOCK_AZD_CONFLICT_VARIABLE:-}" ]]; then
      printf '%s\n' "$MOCK_AZD_CONFLICT_VALUE"
    fi
    ;;
esac
EOF
  chmod +x "$test_root/bin/azd"
  cat >"$test_root/bin/az" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

printf '%s\n' "$*" >>"$MOCK_AZ_LOG"
case "$1 ${2:-}" in
  'group exists')
    printf '%s\n' "${MOCK_AZ_GROUP_EXISTS:-false}"
    ;;
  'account show')
    printf '%s\n' "${MOCK_AZ_ACCOUNT_TYPE:-user}"
    ;;
  'ad signed-in-user')
    printf '%s\n' "${MOCK_AZ_SIGNED_IN_USER_ID:-33333333-3333-3333-3333-333333333333}"
    ;;
esac
EOF
  chmod +x "$test_root/bin/az"
}

run_bootstrap() {
  PATH="$test_root/bin:$PATH" \
    MOCK_AZD_LOG="$test_root/azd.log" \
    MOCK_AZ_LOG="$test_root/az.log" \
    MOCK_AZ_ACCOUNT_TYPE="${MOCK_AZ_ACCOUNT_TYPE:-user}" \
    MOCK_AZ_SIGNED_IN_USER_ID="${MOCK_AZ_SIGNED_IN_USER_ID:-33333333-3333-3333-3333-333333333333}" \
    MOCK_AZD_CONFLICT_VARIABLE="${1:-}" \
    MOCK_AZD_CONFLICT_VALUE="${2:-}" \
    bash "$test_root/scripts/bootstrap-scenario-env.sh" "${test_lane:-01-agents/basic-setup/01a-basic-setup}"
}

run_bootstrap_existing_group() {
  PATH="$test_root/bin:$PATH" \
    MOCK_AZD_LOG="$test_root/azd.log" \
    MOCK_AZ_LOG="$test_root/az.log" \
    MOCK_AZ_GROUP_EXISTS=true \
    bash "$test_root/scripts/bootstrap-scenario-env.sh" '01-agents/basic-setup/01a-basic-setup'
}

run_bootstrap_with_options() {
  PATH="$test_root/bin:$PATH" \
    MOCK_AZD_LOG="$test_root/azd.log" \
    MOCK_AZ_LOG="$test_root/az.log" \
    bash "$test_root/scripts/bootstrap-scenario-env.sh" '01-agents/basic-setup/01a-basic-setup' "$@"
}

make_test_repo

output=$(run_bootstrap)
[[ "$output" == *'Prepared azd environment "test" for lane "01-agents/basic-setup/01a-basic-setup" with resource group "rg-foundrylab-01a-basic-setup-test-a1b2c3d4".'* ]]
grep -qx 'group create --name rg-foundrylab-01a-basic-setup-test-a1b2c3d4 --location italynorth --subscription 22222222-2222-2222-2222-222222222222 --tags SecurityControl=Ignore --output none' "$test_root/az.log"
pass 'accepts an unbound environment and persists a deterministic resource group'

: >"$test_root/azd.log"
: >"$test_root/az.log"
run_bootstrap_with_options --new-instance --environment monitoring --location swedencentral >/dev/null
grep -Eq '^env new monitoring-[0-9a-f]{8}$' "$test_root/azd.log"
grep -q -- '--location swedencentral' "$test_root/az.log"
grep -qx 'AZURE_ENV_NAME=test' "$test_root/.env"
grep -qx 'AZURE_LOCATION=italynorth' "$test_root/.env"
pass 'new-instance environment and region overrides preserve root configuration'
expect_failure 'requires a value' run_bootstrap_with_options --environment
expect_failure 'requires a value' run_bootstrap_with_options --environment ''
expect_failure 'invalid format' run_bootstrap_with_options --location 'invalid region'
expect_failure 'Unknown option' run_bootstrap_with_options --unsupported

: >"$test_root/az.log"
run_bootstrap_existing_group >/dev/null
grep -qx 'group update --name rg-foundrylab-01a-basic-setup-test-a1b2c3d4 --subscription 22222222-2222-2222-2222-222222222222 --set tags.SecurityControl=Ignore --output none' "$test_root/az.log"
pass 'applies the policy exemption tag to an existing resource group'

: >"$test_root/azd.log"
expect_failure 'FOUNDRY_SCENARIO_LANE_ID="01a-standard-setup"' run_bootstrap FOUNDRY_SCENARIO_LANE_ID 01a-standard-setup
! grep -qx 'env set.*' "$test_root/azd.log"
pass 'rejects a lane binding mismatch before environment mutation'

: >"$test_root/azd.log"
expect_failure 'AZURE_RESOURCE_GROUP="rg-other"' run_bootstrap AZURE_RESOURCE_GROUP rg-other
! grep -qx 'env set.*' "$test_root/azd.log"
pass 'rejects a resource group binding mismatch before environment mutation'

! grep -q 'AZURE_MANAGED_COMPUTE_' "$test_root/azd.log"
pass 'does not persist Managed Compute inputs for existing GPT lanes'

test_lane='00-models/00a-foundry-core'
mkdir -p "$test_root/scenarios/$test_lane"
: >"$test_root/scenarios/$test_lane/azure.yaml"
: >"$test_root/azd.log"
: >"$test_root/az.log"
run_bootstrap >/dev/null
grep -qx 'account show --subscription 22222222-2222-2222-2222-222222222222 --query user.type --output tsv' "$test_root/az.log"
grep -qx 'ad signed-in-user show --query id --output tsv' "$test_root/az.log"
grep -q 'AZURE_DEPLOYER_PRINCIPAL_ID=33333333-3333-3333-3333-333333333333' "$test_root/azd.log"
pass '00a-foundry-core persists the signed-in deployer object ID'
grep -q 'AZURE_DEFAULT_MODEL=gpt-4.1-mini' "$test_root/azd.log"
grep -q 'AZURE_DEFAULT_MODEL_VERSION=2025-04-14' "$test_root/azd.log"
pass '00a-foundry-core selects gpt-4.1-mini independently of shared root model defaults'
grep -Eq 'AZURE_APIM_TOKENS_PER_MINUTE=0( |$)' "$test_root/azd.log"
pass '00a-foundry-core keeps the opt-in gateway token limit disabled by default'

: >"$test_root/azd.log"
expect_failure 'AZURE_DEPLOYER_PRINCIPAL_ID="44444444-4444-4444-4444-444444444444"' \
  run_bootstrap AZURE_DEPLOYER_PRINCIPAL_ID 44444444-4444-4444-4444-444444444444
! grep -qx 'env set.*' "$test_root/azd.log"
pass '00a-foundry-core rejects a deployer binding mismatch before environment mutation'

: >"$test_root/azd.log"
: >"$test_root/az.log"
MOCK_AZ_ACCOUNT_TYPE=servicePrincipal \
  expect_failure 'requires Azure CLI authentication as a human user' run_bootstrap
[[ ! -s "$test_root/azd.log" || $(tail -n 1 "$test_root/azd.log") != env\ set* ]]
pass '00a-foundry-core rejects service-principal authentication'

test_lane='02-knowledge/document-intelligence/02a-document-intelligence'
mkdir -p "$test_root/scenarios/$test_lane"
: >"$test_root/scenarios/$test_lane/azure.yaml"
: >"$test_root/azd.log"
: >"$test_root/az.log"
run_bootstrap >/dev/null
grep -qx 'account show --subscription 22222222-2222-2222-2222-222222222222 --query user.type --output tsv' "$test_root/az.log"
grep -qx 'ad signed-in-user show --query id --output tsv' "$test_root/az.log"
grep -q 'AZURE_DEPLOYER_PRINCIPAL_ID=33333333-3333-3333-3333-333333333333' "$test_root/azd.log"
grep -q 'AZURE_DOCUMENT_INTELLIGENCE_SKU=S0' "$test_root/azd.log"
pass '02a-document-intelligence persists its signed-in data-plane caller and Document Intelligence SKU'

: >"$test_root/azd.log"
: >"$test_root/az.log"
AZURE_DOCUMENT_INTELLIGENCE_SKU=invalid \
  expect_failure 'AZURE_DOCUMENT_INTELLIGENCE_SKU must be F0 or S0' run_bootstrap
[[ ! -s "$test_root/azd.log" && ! -s "$test_root/az.log" ]]
pass '02a-document-intelligence rejects an invalid Document Intelligence SKU before Azure calls'

: >"$test_root/azd.log"
: >"$test_root/az.log"
MOCK_AZ_ACCOUNT_TYPE=servicePrincipal \
  expect_failure 'requires Azure CLI authentication as a human user' run_bootstrap
[[ ! -s "$test_root/azd.log" || $(tail -n 1 "$test_root/azd.log") != env\ set* ]]
pass '02a-document-intelligence rejects service-principal authentication'

test_lane='02-knowledge/content-understanding/02a-content-understanding'
mkdir -p "$test_root/scenarios/$test_lane"
: >"$test_root/scenarios/$test_lane/azure.yaml"
: >"$test_root/azd.log"
: >"$test_root/az.log"
expect_failure 'does not support AZURE_LOCATION=italynorth' run_bootstrap
[[ ! -s "$test_root/azd.log" && ! -s "$test_root/az.log" ]]
pass '02a-content-understanding rejects an unsupported region before Azure calls'
sed -i 's/AZURE_LOCATION=italynorth/AZURE_LOCATION=swedencentral/' "$test_root/.env"
run_bootstrap >/dev/null
grep -q 'AZURE_CU_COMPLETION_MODEL=gpt-4.1' "$test_root/azd.log"
grep -q 'AZURE_CU_COMPLETION_MODEL_VERSION=2025-04-14' "$test_root/azd.log"
grep -q 'AZURE_CU_EMBEDDING_MODEL=text-embedding-3-large' "$test_root/azd.log"
grep -q 'AZURE_CU_COMPLETION_MODEL_CAPACITY=10' "$test_root/azd.log"
grep -q 'AZURE_CU_EMBEDDING_MODEL_CAPACITY=1' "$test_root/azd.log"
grep -q 'AZURE_DEPLOYER_PRINCIPAL_ID=33333333-3333-3333-3333-333333333333' "$test_root/azd.log"
! grep -q 'AZURE_MANAGED_COMPUTE_' "$test_root/azd.log"
pass '02a-content-understanding persists independent model inputs and its human caller'

for invalid_setting in \
  'AZURE_CU_COMPLETION_MODEL=invalid/name' \
  'AZURE_CU_COMPLETION_MODEL_VERSION=invalid version' \
  'AZURE_CU_COMPLETION_MODEL_SKU=invalid' \
  'AZURE_CU_COMPLETION_MODEL_CAPACITY=0' \
  'AZURE_CU_EMBEDDING_MODEL=invalid/name' \
  'AZURE_CU_EMBEDDING_MODEL_VERSION=invalid version' \
  'AZURE_CU_EMBEDDING_MODEL_SKU=invalid' \
  'AZURE_CU_EMBEDDING_MODEL_CAPACITY=99999999999'; do
  variable="${invalid_setting%%=*}"
  export "$invalid_setting"
  : >"$test_root/azd.log"
  : >"$test_root/az.log"
  expect_failure 'Content Understanding' run_bootstrap
  [[ ! -s "$test_root/azd.log" && ! -s "$test_root/az.log" ]]
  pass "02a-content-understanding rejects invalid $variable before Azure calls"
  unset "$variable"
done
: >"$test_root/azd.log"
MOCK_AZ_ACCOUNT_TYPE=servicePrincipal \
  expect_failure 'requires Azure CLI authentication as a human user' run_bootstrap
! grep -q '^env set' "$test_root/azd.log"
pass '02a-content-understanding rejects service-principal authentication'
: >"$test_root/azd.log"
expect_failure 'AZURE_DEPLOYER_PRINCIPAL_ID="44444444-4444-4444-4444-444444444444"' \
  run_bootstrap AZURE_DEPLOYER_PRINCIPAL_ID 44444444-4444-4444-4444-444444444444
! grep -q '^env set' "$test_root/azd.log"
pass '02a-content-understanding rejects caller identity rebinding'
sed -i 's/AZURE_LOCATION=swedencentral/AZURE_LOCATION=italynorth/' "$test_root/.env"

for core_lane in 00b-foundry-core 00c-foundry-core; do
  test_lane="00-models/$core_lane"
  mkdir -p "$test_root/scenarios/$test_lane"
  : >"$test_root/scenarios/$test_lane/azure.yaml"
  : >"$test_root/azd.log"
  output=$(run_bootstrap)
  core_id="${core_lane%%-*}"
  core_key="$core_lane"
  [[ "$output" == *"rg-foundrylab-${core_key}-test-a1b2c3d4"* ]]
  grep -q "FOUNDRY_SCENARIO_LANE_ID=$core_key" "$test_root/azd.log"
  grep -q "FOUNDRY_NETWORK_PROFILE=${core_id:2:1}" "$test_root/azd.log"
  grep -q 'AZURE_DEFAULT_MODEL=gpt-5-mini' "$test_root/azd.log"
  grep -q 'AZURE_DEFAULT_MODEL_VERSION=2025-08-07' "$test_root/azd.log"
  ! grep -q 'AZURE_MANAGED_COMPUTE_' "$test_root/azd.log"
  if [[ "$core_id" == 00c ]]; then
    grep -Eq 'AZURE_APIM_TOKENS_PER_MINUTE=0( |$)' "$test_root/azd.log"
  else
    grep -Eq 'AZURE_APIM_TOKENS_PER_MINUTE=5000( |$)' "$test_root/azd.log"
  fi
  pass "$core_key bootstrap uses its own network profile and resource group"
done

test_lane='00-models/00a-managed-compute'
mkdir -p "$test_root/scenarios/$test_lane"
: >"$test_root/scenarios/$test_lane/azure.yaml"
unset AZURE_MANAGED_COMPUTE_MODEL_ID AZURE_MANAGED_COMPUTE_DEPLOYMENT_TEMPLATE_ID AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE
: >"$test_root/azd.log"
: >"$test_root/az.log"
expect_failure 'AZURE_MANAGED_COMPUTE_MODEL_ID is missing' run_bootstrap
[[ ! -s "$test_root/azd.log" && ! -s "$test_root/az.log" ]]
pass 'rejects missing inputs before any Azure or azd call'

export AZURE_MANAGED_COMPUTE_MODEL_ID='azureml://registries/azure-huggingface/models/qwen--qwen3-32b/versions/1'
export AZURE_MANAGED_COMPUTE_DEPLOYMENT_TEMPLATE_ID='azureml://registries/azure-huggingface/deploymenttemplates/qwen--qwen3-32b--40k-nvidia-a100/labels/latest'
export AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE=A100_80GB
export AZURE_MANAGED_COMPUTE_DEPLOYMENT_NAME=qwen3-32b
export AZURE_MANAGED_COMPUTE_INSTANCE_COUNT=1
export AZURE_MANAGED_COMPUTE_INFERENCE_PRINCIPAL_ID=''
export AZURE_MANAGED_COMPUTE_INFERENCE_PRINCIPAL_TYPE=ServicePrincipal
for lane in a b c; do
  test_lane="00-models/00${lane}-managed-compute"
  mkdir -p "$test_root/scenarios/$test_lane"
  : >"$test_root/scenarios/$test_lane/azure.yaml"
  : >"$test_root/azd.log"
  run_bootstrap >/dev/null
  for variable in AZURE_MANAGED_COMPUTE_DEPLOYMENT_NAME AZURE_MANAGED_COMPUTE_MODEL_ID AZURE_MANAGED_COMPUTE_DEPLOYMENT_TEMPLATE_ID AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE AZURE_MANAGED_COMPUTE_INSTANCE_COUNT AZURE_MANAGED_COMPUTE_INFERENCE_PRINCIPAL_ID AZURE_MANAGED_COMPUTE_INFERENCE_PRINCIPAL_TYPE; do
    grep -Fq "$variable=${!variable}" "$test_root/azd.log"
  done
  pass "persists all Managed Compute inputs for 00${lane}-managed-compute"
done

for invalid_setting in \
  'AZURE_MANAGED_COMPUTE_MODEL_ID=https://example.com/model' \
  'AZURE_MANAGED_COMPUTE_DEPLOYMENT_TEMPLATE_ID=invalid-template' \
  'AZURE_MANAGED_COMPUTE_ACCELERATOR_TYPE=unknown' \
  'AZURE_MANAGED_COMPUTE_DEPLOYMENT_NAME=invalid/name' \
  'AZURE_MANAGED_COMPUTE_INSTANCE_COUNT=0' \
  'AZURE_MANAGED_COMPUTE_INSTANCE_COUNT=-1' \
  'AZURE_MANAGED_COMPUTE_INSTANCE_COUNT=1.5' \
  'AZURE_MANAGED_COMPUTE_INSTANCE_COUNT=99999999999999999999999' \
  'AZURE_MANAGED_COMPUTE_INFERENCE_PRINCIPAL_ID=invalid-id' \
  'AZURE_MANAGED_COMPUTE_INFERENCE_PRINCIPAL_TYPE=invalid-type'; do
  variable="${invalid_setting%%=*}"
  previous_value="${!variable}"
  export "$invalid_setting"
  : >"$test_root/azd.log"
  : >"$test_root/az.log"
  expect_failure '' run_bootstrap
  [[ ! -s "$test_root/azd.log" && ! -s "$test_root/az.log" ]]
  pass "rejects $invalid_setting before any Azure or azd call"
  export "$variable=$previous_value"
done

printf 'Completed %d bootstrap environment checks.\n' "$pass_count"