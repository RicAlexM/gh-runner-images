#!/usr/bin/env bash
# Exercise the optional stopped GitHub build clone route with local command
# stand-ins. No virtualization, registry or Xcode download is required.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/home"
export PATH="$tmp/bin:$PATH" BASE_FIXTURE="$tmp" TRACE="$tmp/trace"
export GHCR_USER=octo-user GHCR_TOKEN=fake-base-test-token
export GH_RUNNERS_GITLAB_RUNNER_SHA256
GH_RUNNERS_GITLAB_RUNNER_SHA256=$(printf 'fake-gitlab-helper\n' | shasum -a 256 | awk '{print $1}')
export GH_RUNNERS_MACOS_IPSW=http://example.invalid/unused.ipsw
export GH_RUNNERS_XCODE_XIP="$tmp/does-not-exist.xip"
export GH_RUNNERS_IMPORT_LOCAL=0
source_vm=macos-26-build-20260101T010101-1234
export source_vm
cat >"$tmp/bin/uname" <<'STUB'
#!/bin/sh
printf 'Darwin\n'
STUB
cat >"$tmp/bin/lume" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf 'lume %s\n' "$*" >> "$TRACE"
case $1 in
  ls) printf '[]\n' ;;
  get)
    if [[ $2 == "$source_vm" ]]; then
      printf '[{"name":"%s","status":"%s","machineIdentifier":"%s"}]\n' \
        "$source_vm" "${SOURCE_STATE:-stopped}" "${SOURCE_IDENTIFIER-YmFzZS1pZA==}"
    elif [[ -e $BASE_FIXTURE/running ]]; then
      printf '[{"name":"%s","ipAddress":"192.168.64.22"}]\n' "$2"
    else
      printf '[]\n'
    fi ;;
  clone)
    [[ $2 == "$source_vm" && $3 != "$source_vm" ]]
    printf '%s\n' "$3" > "$BASE_FIXTURE/clone" ;;
  set)
    [[ $2 == "$(cat "$BASE_FIXTURE/clone")" && $3 == --machine-identifier && $4 == YmFzZS1pZA== ]] ;;
  run)
    [[ $2 == "$(cat "$BASE_FIXTURE/clone")" ]]
    for ((i=1;i<=$#;i++)); do
      if [[ ${!i} == --shared-dir ]]; then
        j=$((i+1))
        share_arg=${!j}
        [[ $share_arg == *:ro ]]
        printf '%s\n' "${share_arg%:ro}" > "$BASE_FIXTURE/share"
        break
      fi
    done
    touch "$BASE_FIXTURE/running"
    while [[ -e $BASE_FIXTURE/running ]]; do /bin/sleep 0.02; done ;;
  stop)
    [[ $2 == "$(cat "$BASE_FIXTURE/clone")" ]]
    rm -f "$BASE_FIXTURE/running" ;;
  push) [[ $2 == "$(cat "$BASE_FIXTURE/clone")" ]] ;;
  *) printf 'unexpected Lume action %s\n' "$*" >&2; exit 99 ;;
esac
STUB
cat >"$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf 'curl %s\n' "$*" >> "$TRACE"
[[ ${!#} == */v19.7.0/binaries/gitlab-runner-darwin-arm64 ]]
while [[ $# -gt 0 ]]; do
  if [[ $1 == -o ]]; then
    printf 'fake-gitlab-helper\n' > "$2"
    exit 0
  fi
  shift
done
exit 1
STUB
cat >"$tmp/bin/sleep" <<'STUB'
#!/bin/sh
exec /bin/sleep 0.02
STUB
cat >"$tmp/bin/ssh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
command=${!#}
if [[ $command == true ]]; then
  exit 0
fi
[[ $command == *'bash -s -- 25G83 27.3 27C47 19.7.0 gitlab 1' ]]
cat > "$BASE_FIXTURE/guest-script"
share=$(cat "$BASE_FIXTURE/share")
[[ -f $share/gitlab-runner && -x $share/check-pristine-github.sh ]]
[[ ! -e $share/jitconfig && ! -e $share/gh-runners/jitconfig ]]
if compgen -G "${share}/Xcode_*.xip" >/dev/null || compgen -G "${share}/actions-runner-osx-arm64-*.tar.gz" >/dev/null; then
  printf 'unexpected fresh build assets in base conversion\n' >&2
  exit 1
fi
rm -f "$BASE_FIXTURE/running"
printf 'guest setup complete\n'
exit 255
STUB
chmod 0755 "$tmp/bin/"*
builder="$root/scripts/build-macos-image.sh"
reject() {
  : > "$TRACE"
  if "$@" > "$tmp/output" 2>&1; then
    printf 'unsafe base selection was accepted\n' >&2
    exit 1
  fi
  if grep -Eq '^lume (clone|run|set|push|create|setup)' "$TRACE"; then
    printf 'rejected base selection reached VM mutation\n' >&2
    exit 1
  fi
}
reject env GH_RUNNERS_MACOS_BASE_VM="$source_vm" bash "$builder" macos-26
reject env GH_RUNNERS_MACOS_BASE_VM="$source_vm" bash "$builder" macos-15-gitlab
reject env GH_RUNNERS_MACOS_BASE_VM=runner-template-abcd-a bash "$builder" macos-26-gitlab
reject env GH_RUNNERS_MACOS_BASE_VM="$source_vm" SOURCE_STATE=running bash "$builder" macos-26-gitlab
reject env GH_RUNNERS_MACOS_BASE_VM="$source_vm" SOURCE_IDENTIFIER= bash "$builder" macos-26-gitlab
: > "$TRACE"
GH_RUNNERS_MACOS_BASE_VM="$source_vm" bash "$builder" macos-26-gitlab
clone=$(cat "$tmp/clone")
[[ $clone == macos-26-gitlab-build-* && $clone != "$source_vm" ]]
grep -Fxq "lume clone $source_vm $clone" "$TRACE"
grep -Fxq "lume set $clone --machine-identifier YmFzZS1pZA==" "$TRACE"
grep -q "^lume push $clone .*:macos-26-gitlab " "$TRACE"
[[ $(grep -c '^curl ' "$TRACE") == 1 ]]
if grep -Eq '^lume (create|setup)|^lume (run|stop|delete|set) macos-26-build-' "$TRACE"; then
  printf 'fresh restore or source VM mutation reached during base conversion\n' >&2
  exit 1
fi
# The guest script is checked without executing guest-destructive commands
# on the test host. Verify pin checks precede the existing runner removal.
python3 - "$tmp/guest-script" <<'PY'
import sys
text = open(sys.argv[1]).read()
base = text.index("if [[ $reuse_base == 1 ]]; then")
remove = text.index("as_root rm -rf /Users/lume/actions-runner", base)
assert text.index('sw_vers -buildVersion') < base
assert text.index('verify_xcode\n', base) < remove
assert text.index('"$pristine" /Users/lume/actions-runner', base) < remove
assert text.index('launchctl bootout "$agent"', base) < remove
assert 'if [[ $reuse_base == 0 ]]; then\n  cd /Users/lume\n  xip --expand' in text
PY
# Separately exercise the actual guest's non-mutating pristine check.
runner="$tmp/runner"
mkdir -p "$runner/bin"
touch "$runner/bin/Runner.Listener" "$runner/config.sh"
chmod 0755 "$runner/bin/Runner.Listener"
pristine="$root/macos/check-pristine-github.sh"
"$pristine" "$runner"
for forbidden in .runner .credentials .credentials_rsaparams .service .env .path jitconfig; do
  touch "$runner/$forbidden"
  if "$pristine" "$runner" >/dev/null 2>&1; then
    printf 'pristine check accepted %s\n' "$forbidden" >&2
    exit 1
  fi
  [[ -e $runner/$forbidden ]]
  rm "$runner/$forbidden"
done
mkdir "$runner/_work"
if "$pristine" "$runner" >/dev/null 2>&1; then
  printf 'pristine check accepted an existing job workspace\n' >&2
  exit 1
fi
rmdir "$runner/_work"
ln -s "$tmp/nonexistent" "$runner/.credentials"
if "$pristine" "$runner" >/dev/null 2>&1; then
  printf 'pristine check accepted a dangling credential link\n' >&2
  exit 1
fi
printf 'macOS base VM reuse checks passed\n'
