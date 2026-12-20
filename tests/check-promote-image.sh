#!/usr/bin/env bash
# Exercise date-tag promotion without a registry or Docker.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/curl" <<'STUB'
#!/usr/bin/env bash
case "${!#}" in
  */token) printf '{"token":"fake-token"}\n' ;;
  */manifests/sha256:*) printf '%s' "${TEST_INDEX_STATUS:-200}" ;;
  */manifests/*) printf '%s' "$TEST_STATUS" ;;
  *) exit 1 ;;
esac
STUB
cat >"$tmp/docker" <<'STUB'
#!/usr/bin/env bash
case "$3" in
  create) printf '%s\n' "$*" >>"$TEST_LOG" ;;
  inspect) printf '{"digest":"%s"}\n' "$DIGEST" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$tmp/curl" "$tmp/docker"
export PATH="$tmp:$PATH"
export GITHUB_ACTOR=octo-user GITHUB_TOKEN=fake-github-token
export IMAGE=ghcr.io/acme-labs/images NAME=ubuntu-24.04 RUNNER_VERSION=2.1.0 DATE=20270101
export DIGEST=sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export TEST_LOG="$tmp/publish.log"
promote="$root/.github/scripts/promote-image.sh"
TEST_STATUS=404 "$promote"
grep -Fq ':ubuntu-24.04-2.1.0-20270101' "$TEST_LOG"
: >"$TEST_LOG"
TEST_STATUS=200 "$promote"
if grep -Fq ':ubuntu-24.04-2.1.0-20270101' "$TEST_LOG"; then
  echo 'existing date tag was overwritten' >&2
  exit 1
fi
grep -Fq ':ubuntu-24.04-2.1.0' "$TEST_LOG"
for status in 401 403 500 000; do
  : >"$TEST_LOG"
  if TEST_STATUS="$status" "$promote"; then
    printf 'unexpected registry status %s was accepted\n' "$status" >&2
    exit 1
  fi
  [[ ! -s "$TEST_LOG" ]]
done
if TEST_INDEX_STATUS=404 TEST_STATUS=404 "$promote"; then
  echo 'missing or unreadable known index was accepted' >&2
  exit 1
fi
[[ ! -s "$TEST_LOG" ]]
printf 'image promotion check passed\n' 
