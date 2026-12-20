#!/usr/bin/env bash
# A missing or malformed asset digest must fail before Docker is invoked.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/curl" <<'STUB'
#!/usr/bin/env bash
digest=sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
case "${!#}" in
  *actions/runner*)
    if [[ ${MISSING_RUNNER:-} == yes ]]; then
      printf '{"tag_name":"v2.1.0","assets":[]}\n'
    else
      printf '{"tag_name":"v2.1.0","assets":[{"name":"actions-runner-linux-x64-2.1.0.tar.gz","digest":"%s"},{"name":"actions-runner-linux-arm64-2.1.0.tar.gz","digest":"%s"}]}\n' "$digest" "$digest"
    fi
    ;;
  *mikefarah/yq*)
    [[ ${INVALID_YQ:-} != yes ]] || digest=sha256:invalid
    printf '{"tag_name":"v4.9.0","assets":[{"name":"yq_linux_amd64","digest":"%s"},{"name":"yq_linux_arm64","digest":"%s"}]}\n' "$digest" "$digest"
    ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$tmp/curl"
export PATH="$tmp:$PATH"
[[ $("$root/scripts/resolve-versions.sh" | wc -l | tr -d ' ') == 6 ]]
if MISSING_RUNNER=yes "$root/scripts/resolve-versions.sh"; then
  echo 'missing runner digest accepted' >&2
  exit 1
fi
if INVALID_YQ=yes "$root/scripts/resolve-versions.sh"; then
  echo 'invalid yq digest accepted' >&2
  exit 1
fi
printf 'release pin resolver check passed\n'
