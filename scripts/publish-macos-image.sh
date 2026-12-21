#!/usr/bin/env bash
# Publish a completed local Lume image. Optional local import keeps the
# production template pinned during publication and verifies the clone before
# switching it to the new manifest.
set -euo pipefail

if [[ $# -ne 5 ]]; then
  printf 'usage: %s <registry> <organization> <image-name> <tag> <vm>\n' "$0" >&2
  exit 2
fi
registry=$1
org=$2
image_name=$3
tag=$4
vm=$5
ref="${registry}/${org}/${image_name}:${tag}"
runner_bin=""

die() { printf 'publish-macos-image: %s\n' "$*" >&2; exit 1; }

user=${GHCR_USER:-}
token=${GHCR_TOKEN:-}
if [[ -z $token ]] && command -v gh >/dev/null; then
  token=$(gh auth token)
  if [[ -z $user ]]; then
    user=$(gh api user --jq .login)
  fi
fi
[[ -n $user && -n $token ]] || die "set GHCR_USER and GHCR_TOKEN, or log in with gh"

if [[ ${GH_RUNNERS_IMPORT_LOCAL:-0} == 1 ]]; then
  runner_bin=$(command -v gh-runners) || die "local import requires an installed gh-runners controller"
  sudo "$runner_bin" image hold "$ref" || die "could not hold the active local template"
fi

# lume reads the registry login from the environment.
if ! GHCR_USERNAME="$user" GHCR_TOKEN="$token" \
  lume push "$vm" "${image_name}:${tag}" --registry "$registry" --organization "$org"; then
  if [[ -n $runner_bin ]]; then
    printf 'The previous local template remains held. Resume refresh with: sudo gh-runners image resume %s\n' "$ref" >&2
  fi
  die "push failed"
fi
printf 'pushed %s from %s\n' "$ref" "$vm"

if [[ -n $runner_bin ]]; then
  if ! sudo "$runner_bin" image import "$ref" "$vm"; then
    printf 'Publication succeeded; the previous local template remains held. Retry: sudo gh-runners image import %s %s\n' "$ref" "$vm" >&2
    die "local import failed"
  fi
  printf 'verified and imported %s from local VM %s\n' "$ref" "$vm"
fi
