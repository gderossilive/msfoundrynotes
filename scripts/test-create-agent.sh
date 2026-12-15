#!/usr/bin/env bash

set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT
mkdir -p "$test_root/scripts" "$test_root/bin" "$test_root/scenarios/01-agents/basic-setup/app" \
  "$test_root/scenarios/01-agents/basic-setup/01a-basic-setup"
cp "$repo_root/scripts/create-agent.sh" "$repo_root/scripts/scenario-metadata.sh" "$test_root/scripts/"
lane="$test_root/scenarios/01-agents/basic-setup/01a-basic-setup"
touch "$lane/azure.yaml"
printf '%s\n' '{"name":"foundrylab-01-agent","instructions":"Answer clearly. Say \"unknown\" when unsure.\nDo not claim tool access."}' \
  >"$test_root/scenarios/01-agents/basic-setup/app/agent.json"

cat >"$test_root/bin/azd" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >>"$MOCK_ROOT/azd.log"
case "$1 $2" in
  'env get-values')
    printf '%s\n' '{"AZURE_AI_ACCOUNT_NAME":"testaccount","AZURE_AI_PROJECT_NAME":"testproject","AZURE_AI_MODEL_DEPLOYMENT_NAME":"deployed-model","AZURE_SUBSCRIPTION_ID":"22222222-2222-2222-2222-222222222222"}' \
      | jq --arg key "${MOCK_MISSING_OUTPUT:-}" --arg model "${MOCK_MODEL:-deployed-model}" '.AZURE_AI_MODEL_DEPLOYMENT_NAME = $model | del(.[$key])'
    ;;
  'env set') ;;
  *) exit 2 ;;
esac
EOF
cat >"$test_root/bin/az" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >>"$MOCK_ROOT/az.log"
method='' url='' body='' resource='' subscription=''
while [[ $# -gt 0 ]]; do
  case "$1" in
    --method) method="$2"; shift ;;
    --url) url="$2"; shift ;;
    --body) body="$2"; shift ;;
    --resource) resource="$2"; shift ;;
    --subscription) subscription="$2"; shift ;;
  esac
  shift
done
[[ "$resource" == https://ai.azure.com ]]
[[ "$subscription" == 22222222-2222-2222-2222-222222222222 ]]
[[ "$url" == https://testaccount.services.ai.azure.com/api/projects/testproject/* ]]
if [[ "${MOCK_FAILURE:-}" == true ]]; then
  printf 'Forbidden\n' >&2
  exit 1
fi
if [[ "$method" == post ]]; then
  if [[ "${MOCK_INVALID_CREATION:-}" == true ]]; then
    printf '{}\n'
    exit 0
  fi
  [[ "$url" == */agents/foundrylab-01-agent/versions?api-version=v1 ]]
  jq -e --arg model "${MOCK_MODEL:-deployed-model}" '.definition.kind == "prompt" and .definition.model == $model
    and (.definition.instructions | contains("\"unknown\""))' <<<"$body" >/dev/null
  jq -c '. + {name: "foundrylab-01-agent", version: "2"}' <<<"$body" >"$MOCK_ROOT/version.json"
  cat "$MOCK_ROOT/version.json"
elif [[ "$url" == */versions\?* ]]; then
  if [[ "${MOCK_INVALID_VERSIONS:-}" == true ]]; then
    printf '{}\n'
    exit 0
  fi
  jq -c '{data: [.]}' "$MOCK_ROOT/version.json"
elif [[ -f "$MOCK_ROOT/version.json" ]]; then
  if [[ "${MOCK_PAGINATED:-}" == true && "$url" != *'after=other-agent'* ]]; then
    printf '%s\n' '{"data":[{"id":"other-agent","name":"other-agent"}],"has_more":true,"last_id":"other-agent"}'
  else
    printf '%s\n' '{"data":[{"name":"foundrylab-01-agent"}],"has_more":false}'
  fi
else
  printf '%s\n' '{"data":[],"has_more":false}'
fi
EOF
chmod +x "$test_root/bin/az" "$test_root/bin/azd"
export PATH="$test_root/bin:$PATH" MOCK_ROOT="$test_root" AZURE_ENV_NAME=test-env
unset AZURE_SKIP_AGENT_CREATION

run_creation() {
  bash "$test_root/scripts/create-agent.sh" "$lane"
}

run_creation
grep -q '^env set AZURE_AI_AGENT_NAME foundrylab-01-agent --environment test-env$' "$test_root/azd.log"
grep -q '^env set AZURE_AI_AGENT_VERSION 2 --environment test-env$' "$test_root/azd.log"
printf '[PASS] Creates a prompt agent using the lane model and persists its name/version.\n'

: >"$test_root/az.log"
run_creation
! grep -q -- '--method post' "$test_root/az.log"
printf '[PASS] Reruns reuse the existing version.\n'

: >"$test_root/az.log"
MOCK_PAGINATED=true run_creation
! grep -q -- '--method post' "$test_root/az.log"
grep -q 'after=other-agent' "$test_root/az.log"
printf '[PASS] Agent discovery follows pagination.\n'

jq '.definition.model = "old-model"' "$test_root/version.json" >"$test_root/old-version.json"
mv "$test_root/old-version.json" "$test_root/version.json"
: >"$test_root/az.log"
run_creation
grep -q -- '--method post' "$test_root/az.log"
printf '[PASS] A changed definition creates a new version under the same name.\n'

: >"$test_root/az.log"
AZURE_SKIP_AGENT_CREATION=true run_creation
[[ ! -s "$test_root/az.log" ]]
printf '[PASS] Explicit deferral makes no data-plane calls.\n'

: >"$test_root/azd.log"
if output=$(MOCK_FAILURE=true run_creation 2>&1); then
  printf '[FAIL] Expected a data-plane failure.\n' >&2
  exit 1
fi
[[ "$output" == *'Azure AI User'* && "$output" == *'VNet'* ]]
! grep -q '^env set ' "$test_root/azd.log"
printf '[PASS] Permission/network failures stop deployment without persisting success.\n'

expect_failure() {
  local expected="$1" output
  shift
  : >"$test_root/azd.log"
  if output=$("$@" 2>&1); then
    printf '[FAIL] Expected failure: %s\n' "$expected" >&2
    exit 1
  fi
  [[ "$output" == *"$expected"* ]]
  ! grep -q '^env set ' "$test_root/azd.log"
  printf '[PASS] %s\n' "$expected"
}

: >"$test_root/az.log"
MOCK_INVALID_VERSIONS=true expect_failure 'Invalid Foundry agent versions response' run_creation
! grep -q -- '--method post' "$test_root/az.log"

rm "$test_root/version.json"
MOCK_INVALID_CREATION=true expect_failure 'Invalid Foundry agent version response' run_creation

: >"$test_root/az.log"
MOCK_MISSING_OUTPUT=AZURE_AI_MODEL_DEPLOYMENT_NAME expect_failure 'Missing AZURE_AI_MODEL_DEPLOYMENT_NAME' run_creation
[[ ! -s "$test_root/az.log" ]]
AZURE_SKIP_AGENT_CREATION=maybe expect_failure 'must be true or false' run_creation

jq '.name = "invalid-name-"' "$test_root/scenarios/01-agents/basic-setup/app/agent.json" >"$test_root/invalid-agent.json"
mv "$test_root/invalid-agent.json" "$test_root/scenarios/01-agents/basic-setup/app/agent.json"
expect_failure 'Invalid agent manifest' run_creation
[[ ! -s "$test_root/az.log" ]]

mkdir -p "$test_root/scenarios/00-models/00a-foundry-core"
touch "$test_root/scenarios/00-models/00a-foundry-core/azure.yaml"
expect_failure 'supported only in layer 01' bash "$test_root/scripts/create-agent.sh" \
  "$test_root/scenarios/00-models/00a-foundry-core"

lane_count=0
for configuration in "$repo_root"/scenarios/*/*/azure.yaml "$repo_root"/scenarios/*/*/*/azure.yaml; do
  lane_name=$(basename "$(dirname "$configuration")")
  if [[ ! "$lane_name" =~ ^01[abc]-.+$ ]]; then
    ! grep -q 'create-agent.sh' "$configuration"
    continue
  fi
  grep -q '^  postprovision:$' "$configuration"
  grep -Eq '^    run: bash (\.\./){4}scripts/create-agent.sh \.$' "$configuration"
  grep -q '^    continueOnError: false$' "$configuration"
  family_root=$(dirname "$(dirname "$configuration")")
  jq -e '(.name | test("^foundrylab-[0-9]{2}-agent$")) and (.instructions | length > 0)' "$family_root/app/agent.json" >/dev/null
  lane_count=$((lane_count + 1))
done
[[ "$lane_count" == 2 ]]
printf '[PASS] Both lanes in layer 01 create an agent; the other lanes remain infrastructure-only.\n'
