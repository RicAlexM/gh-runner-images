#!/usr/bin/env bash
# =============================================================================
# check-linux-platforms.sh: the published Linux tags are built for amd64 and
# arm64, and a later job combines the two into one manifest list.
# No Docker and no network.
# =============================================================================
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
wf="$root/.github/workflows/images.yml"
fails=0

pass() { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; fails=$((fails + 1)); }

for name in ubuntu-24.04 ubuntu-24.04-tools ubuntu-26.04; do
  for arch in amd64 arm64; do
    if grep -Eq "name: ${name}, .* arch: ${arch}," "$wf"; then
      pass "$name is built for $arch"
    else
      fail "$name is built for $arch"
    fi
  done
done

if grep -Eq '^  manifest:' "$wf"; then
  pass "manifest job publishes one tag for both architectures"
else
  fail "manifest job publishes one tag for both architectures"
fi

if grep -Eq 'platforms: linux/\$\{\{ matrix\.arch \}\}' "$wf"; then
  pass "each build uses its own architecture"
else
  fail "each build uses its own architecture"
fi

if grep -Eq 'platforms: linux/amd64$' "$wf"; then
  fail "a build is still pinned to linux/amd64"
else
  pass "no build is pinned to linux/amd64"
fi

if grep -F 'pattern: digest-' "$wf" || grep -F 'pattern: sbom-' "$wf"; then
  fail "artifact patterns treat ubuntu-24.04-tools as ubuntu-24.04"
else
  pass "artifact downloads are not prefix patterns"
fi

for arch in amd64 arm64; do
  if grep -Fq "name: digest-\${{ matrix.name }}-${arch}" "$wf" \
    && grep -Fq "name: sbom-\${{ matrix.name }}-${arch}" "$wf"; then
    pass "manifest downloads the $arch digest and SBOM by exact name"
  else
    fail "manifest downloads the $arch digest and SBOM by exact name"
  fi
done

if [[ $(grep -c 'scripts/resolve-versions.sh |' "$wf") -eq 1 ]] &&
   grep -Fq 'needs: [lint, versions]' "$wf"; then
  pass "all architectures use one set of release pins"
else
  fail "release pins are resolved separately"
fi

if [[ $(grep -c 'uses: docker/build-push-action@' "$wf") -eq 1 ]] &&
   grep -Fq "docker tag \"local/\$NAME\" \"\$staging\"" "$wf" &&
   grep -Fq ".config.digest == \$config" "$wf"; then
  pass "the image that was tested is pushed and verified"
else
  fail "publication can replace the tested build"
fi

if [[ $(grep -Fc "github.ref == 'refs/heads/main' && github.event_name != 'pull_request'" "$wf") -eq 2 ]]; then
  pass "only main can push staging and public tags"
else
  fail "non-main workflow can publish a runner image"
fi

if [ "$fails" -ne 0 ]; then
  printf '%d check(s) failed\n' "$fails" >&2
  exit 1
fi
printf 'linux platform check passed\n'
