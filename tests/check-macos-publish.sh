#!/usr/bin/env bash
# Exercise publish/hold/import ordering with stand-ins; no VM or network.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
cat > "$tmp/bin/lume" <<'STUB'
#!/usr/bin/env bash
printf 'lume %s\n' "$*" >> "$TRACE"
exit "${PUSH_STATUS:-0}"
STUB
cat > "$tmp/bin/gh-runners" <<'STUB'
#!/usr/bin/env bash
printf 'runner %s\n' "$*" >> "$TRACE"
if [[ $1 == image && $2 == import ]]; then exit "${IMPORT_STATUS:-0}"; fi
STUB
cat > "$tmp/bin/sudo" <<'STUB'
#!/usr/bin/env bash
exec "$@"
STUB
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" TRACE="$tmp/trace" GHCR_USER=octo-user GHCR_TOKEN=fake-test-token
publish="$root/scripts/publish-macos-image.sh"
ref=ghcr.io/acme-labs/runner-images:macos-15
args=(ghcr.io acme-labs runner-images macos-15 macos-15-build-test)
push='lume push macos-15-build-test runner-images:macos-15 --registry ghcr.io --organization acme-labs'
hold="runner image hold $ref"
import="runner image import $ref macos-15-build-test"

GH_RUNNERS_IMPORT_LOCAL=0 bash "$publish" "${args[@]}"
[[ $(cat "$TRACE") == "$push" ]]
: > "$TRACE"
GH_RUNNERS_IMPORT_LOCAL=1 bash "$publish" "${args[@]}"
[[ $(cat "$TRACE") == "$(printf '%s\n' "$hold" "$push" "$import")" ]]
: > "$TRACE"
if GH_RUNNERS_IMPORT_LOCAL=1 PUSH_STATUS=1 bash "$publish" "${args[@]}" > "$tmp/output" 2>&1; then
  printf 'failed push was accepted\n' >&2
  exit 1
fi
[[ $(cat "$TRACE") == "$(printf '%s\n' "$hold" "$push")" ]]
grep -q 'previous local template remains held' "$tmp/output"
: > "$TRACE"
if GH_RUNNERS_IMPORT_LOCAL=1 IMPORT_STATUS=1 bash "$publish" "${args[@]}" > "$tmp/output" 2>&1; then
  printf 'failed import was accepted\n' >&2
  exit 1
fi
[[ $(cat "$TRACE") == "$(printf '%s\n' "$hold" "$push" "$import")" ]]
grep -q 'Publication succeeded; the previous local template remains held' "$tmp/output"
if grep -q 'fake-test-token' "$TRACE" "$tmp/output"; then
  printf 'registry token leaked into command arguments or output\n' >&2
  exit 1
fi
printf 'macOS publish/import checks passed\n'
