#!/usr/bin/env bash
# Update the Hermes Desktop source pin in flake.nix.
#
# Usage:
#   ./update.sh              # pin to the latest stable GitHub release
#   ./update.sh v0.23.6      # pin a specific release (also accepts 0.23.6)
#
# Requires: curl, jq, flock, sed (GNU).

set -euo pipefail

err() { printf 'error: %s\n' "$*" >&2; exit 1; }

[[ $# -le 1 ]] || err "usage: $0 [version]"

if [[ $# -eq 1 ]]; then
  tag="v${1#v}"
else
  tag=$(curl -fsSL https://api.github.com/repos/NousResearch/hermes-agent/releases/latest \
    | jq -er '.tag_name') || err "could not resolve the latest Hermes release"
fi
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || err "invalid Hermes release tag: $tag"

cd "$(dirname "${BASH_SOURCE[0]}")/../../.."
exec {lock_fd}<.
flock -x "$lock_fd"

pin_pattern='^([[:space:]]*url = "github:NousResearch/hermes-agent/)(v[0-9]+\.[0-9]+\.[0-9]+)(";[[:space:]]*)$'
current_tag=$(sed -nE "s|$pin_pattern|\\2|p" flake.nix)
[[ "$current_tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || err "expected one Hermes release pin in flake.nix"

if [[ "$tag" == "$current_tag" ]]; then
  printf 'Hermes is already pinned to %s.\n' "$tag"
  exit 0
fi

sed -i -E "s|$pin_pattern|\\1${tag}\\3|" flake.nix
printf 'Pinned Hermes to %s in flake.nix.\n' "$tag"
