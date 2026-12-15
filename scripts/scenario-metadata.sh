#!/usr/bin/env bash

set -euo pipefail

fail_scenario_layout() {
  printf '%s\n' "$1" >&2
  return 2
}

resolve_scenario_lane() {
  local repo_root="$1"
  local lane_reference="$2"
  local lane_dir parent_dir layer_dir family_dir lane_name layer_name lane_level lane_letter lane_slug lane_network lane_profile

  [[ "$lane_reference" != /* ]] || {
    fail_scenario_layout 'Scenario lane must be relative to scenarios/.'
    return
  }

  lane_dir="$repo_root/scenarios/$lane_reference"
  [[ -f "$lane_dir/azure.yaml" ]] || {
    fail_scenario_layout "Scenario lane '$lane_reference' does not contain azure.yaml."
    return
  }

  lane_name=$(basename "$lane_dir")
  parent_dir=$(dirname "$lane_dir")

  # Layer 00 keeps its lanes directly below the layer; every other layer groups lanes by family.
  if [[ "$(dirname "$parent_dir")" == "$repo_root/scenarios" ]]; then
    layer_dir="$parent_dir"
    family_dir=''
  else
    layer_dir=$(dirname "$parent_dir")
    family_dir="$parent_dir"
    [[ "$(dirname "$layer_dir")" == "$repo_root/scenarios" ]] || {
      fail_scenario_layout "Scenario lane '$lane_reference' must be <layer>/<lane> or <layer>/<family>/<lane>."
      return
    }
  fi
  layer_name=$(basename "$layer_dir")

  if [[ ! "$layer_name" =~ ^([0-9]{2})-(.+)$ ]]; then
    fail_scenario_layout "Layer directory '$layer_name' must start with a two-digit identifier."
    return
  fi

  # The letter selects the network (a public, b managed-vnet, c byo-vnet); it never identifies a family.
  if [[ ! "$lane_name" =~ ^([0-9]{2})([abc])-([a-z][a-z0-9-]*)$ ]]; then
    fail_scenario_layout "Lane directory '$lane_name' has an invalid name."
    return
  fi
  lane_level="${BASH_REMATCH[1]}"
  lane_letter="${BASH_REMATCH[2]}"
  lane_slug="${BASH_REMATCH[3]}"

  [[ "$lane_level" == "${layer_name%%-*}" ]] || {
    fail_scenario_layout "Lane '$lane_name' does not match layer '$layer_name'."
    return
  }

  if [[ -z "$family_dir" ]]; then
    # The family that owns the layer directory declares its slug in <layer>/scenario.json; other families live in subdirectories.
    if [[ -f "$layer_dir/scenario.json" ]] \
      && grep -Eq "\"slug\"[[:space:]]*:[[:space:]]*\"$lane_slug\"" "$layer_dir/scenario.json"; then
      family_dir="$layer_dir"
    else
      family_dir="$layer_dir/$lane_slug"
    fi
  elif [[ "$(basename "$family_dir")" != "$lane_slug" ]]; then
    fail_scenario_layout "Lane '$lane_name' does not use family slug '$(basename "$family_dir")'."
    return
  fi

  case "$lane_letter" in
    a) lane_network=public ;;
    b) lane_network=managed-vnet ;;
    c) lane_network=byo-vnet ;;
  esac
  lane_profile="$lane_letter"

  SCENARIO_LAYER_DIR="$layer_dir"
  # Directory that owns app/, blog/, README.md and scenario.json for the lane.
  SCENARIO_LEVEL_DIR="$family_dir"
  SCENARIO_LANE_DIR="$lane_dir"
  SCENARIO_LAYER_ID="$lane_level"
  # A scenario is a family: its ID is the family slug. The lane ID is the lane directory name.
  SCENARIO_ID="$lane_slug"
  SCENARIO_NETWORK="$lane_network"
  SCENARIO_LANE_ID="$lane_name"
  SCENARIO_NETWORK_PROFILE="$lane_profile"
}
