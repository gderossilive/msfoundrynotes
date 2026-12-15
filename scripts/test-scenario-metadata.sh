#!/usr/bin/env bash

set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo_root/scripts/scenario-metadata.sh"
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

make_lane() {
  local relative_path="$1"
  mkdir -p "$test_root/scenarios/$relative_path"
  : >"$test_root/scenarios/$relative_path/azure.yaml"
}

make_lane '01-agents/standard-setup/01a-standard-setup'
resolve_scenario_lane "$test_root" '01-agents/standard-setup/01a-standard-setup'
[[ "$SCENARIO_LAYER_ID" == 01 ]]
[[ "$SCENARIO_ID" == standard-setup ]]
[[ "$SCENARIO_LANE_ID" == 01a-standard-setup ]]
[[ "$SCENARIO_NETWORK" == public ]]
[[ "$SCENARIO_NETWORK_PROFILE" == a ]]
[[ "$SCENARIO_LAYER_DIR" == "$test_root/scenarios/01-agents" ]]
[[ "$SCENARIO_LEVEL_DIR" == "$test_root/scenarios/01-agents/standard-setup" ]]
pass 'letter a selects the public network'

make_lane '01-agents/standard-setup/01b-standard-setup'
resolve_scenario_lane "$test_root" '01-agents/standard-setup/01b-standard-setup'
[[ "$SCENARIO_NETWORK_PROFILE" == b ]]
[[ "$SCENARIO_NETWORK" == managed-vnet ]]
[[ "$SCENARIO_LANE_ID" == 01b-standard-setup ]]
pass 'letter b selects the managed VNet'

make_lane '01-agents/standard-setup/01c-standard-setup'
resolve_scenario_lane "$test_root" '01-agents/standard-setup/01c-standard-setup'
[[ "$SCENARIO_NETWORK_PROFILE" == c ]]
[[ "$SCENARIO_NETWORK" == byo-vnet ]]
[[ "$SCENARIO_LANE_ID" == 01c-standard-setup ]]
pass 'letter c selects the BYO VNet'

make_lane '01-agents/standard-setup-uami/01a-standard-setup-uami'
resolve_scenario_lane "$test_root" '01-agents/standard-setup-uami/01a-standard-setup-uami'
[[ "$SCENARIO_ID" == standard-setup-uami ]]
[[ "$SCENARIO_LANE_ID" == 01a-standard-setup-uami ]]
pass 'the family slug is the scenario ID, whatever the network letter'

make_lane '00-models/00a-foundry-core'
printf '{"layer": "00", "slug": "foundry-core"}\n' >"$test_root/scenarios/00-models/scenario.json"
resolve_scenario_lane "$test_root" '00-models/00a-foundry-core'
[[ "$SCENARIO_LEVEL_DIR" == "$test_root/scenarios/00-models" ]]
[[ "$SCENARIO_ID" == foundry-core ]]
[[ "$SCENARIO_LANE_ID" == 00a-foundry-core ]]
pass 'the family declared in the layer scenario.json owns the layer directory'

make_lane '00-models/00c-managed-compute'
resolve_scenario_lane "$test_root" '00-models/00c-managed-compute'
[[ "$SCENARIO_LEVEL_DIR" == "$test_root/scenarios/00-models/managed-compute" ]]
[[ "$SCENARIO_LANE_ID" == 00c-managed-compute ]]
[[ "$SCENARIO_NETWORK" == byo-vnet ]]
pass 'layer 00 secondary family resolves to its sibling directory'

expect_failure 'does not contain azure.yaml' resolve_scenario_lane "$test_root" '01-agents/standard-setup'
expect_failure 'must be relative' resolve_scenario_lane "$test_root" /tmp/scenario

make_lane '03-standard-setup/01a-standard-setup'
expect_failure 'does not match layer' resolve_scenario_lane "$test_root" '03-standard-setup/01a-standard-setup'

make_lane '01-agents/standard-setup/01a-basic-setup'
expect_failure 'does not use family slug' resolve_scenario_lane "$test_root" '01-agents/standard-setup/01a-basic-setup'

make_lane '01-agents/standard-setup/01a-standard-setup-public'
expect_failure 'does not use family slug' resolve_scenario_lane "$test_root" '01-agents/standard-setup/01a-standard-setup-public'

make_lane '04-infra/standard-setup-apim/04d-standard-setup-apim'
expect_failure 'has an invalid name' resolve_scenario_lane "$test_root" '04-infra/standard-setup-apim/04d-standard-setup-apim'

printf 'Completed %d scenario metadata checks.\n' "$pass_count"
