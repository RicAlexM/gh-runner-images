#!/usr/bin/env bash
# Promote a validated index. Date tags are write-once; a registry error
# must stop publication instead of being mistaken for a missing tag.
set -euo pipefail

: "${IMAGE:?}" "${NAME:?}" "${RUNNER_VERSION:?}" "${DATE:?}" "${DIGEST:?}"
date_tag="$NAME-$RUNNER_VERSION-$DATE"
repo=${IMAGE#ghcr.io/}
registry_token=$(curl -fsS --retry 3 --get \
  --user "${GITHUB_ACTOR}:${GITHUB_TOKEN}" \
  --data-urlencode "service=ghcr.io" \
  --data-urlencode "scope=repository:$repo:pull" \
  https://ghcr.io/token | jq -er '.token // .access_token | select(length > 0)')
if [[ ${GITHUB_ACTIONS:-} == true ]]; then
  printf '::add-mask::%s\n' "$registry_token"
fi
manifest_status() {
  curl -sS --retry 3 --head --output /dev/null --write-out '%{http_code}' \
    --header "Authorization: Bearer $registry_token" \
    --header 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json' \
    "https://ghcr.io/v2/$repo/manifests/$1"
}
# Some registries hide private packages behind 404. Verify the same token
# can read this package's known index before treating a missing tag as absent.
status=$(manifest_status "$DIGEST")
[[ "$status" == 200 ]] || { echo "Cannot read verified index: HTTP $status" >&2; exit 1; }
status=$(manifest_status "$date_tag")
tags=("$NAME" "$NAME-$RUNNER_VERSION")
case "$status" in
  200) printf 'Retaining the existing date tag %s\n' "$date_tag" ;;
  404) tags+=("$date_tag") ;;
  *) printf 'Could not check date tag %s: HTTP %s\n' "$date_tag" "$status" >&2; exit 1 ;;
esac

args=()
for tag in "${tags[@]}"; do
  args+=(-t "${IMAGE}:${tag}")
done
docker buildx imagetools create "${args[@]}" "${IMAGE}@${DIGEST}"
for tag in "${tags[@]}"; do
  published=$(docker buildx imagetools inspect "${IMAGE}:${tag}" --format '{{json .Manifest}}' | jq -er '.digest')
  [[ "$published" == "$DIGEST" ]] || { echo "wrong digest published for $tag" >&2; exit 1; }
done
