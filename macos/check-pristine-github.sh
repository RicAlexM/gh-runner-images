#!/usr/bin/env bash
# A reusable GitHub base must still contain its original unpacked runner and
# no registration, credential or job workspace state. This checks filenames
# only; it never reads credential contents or modifies any file.
set -euo pipefail
if [[ $# -ne 1 ]]; then
  printf 'usage: %s <unregistered-actions-runner-directory>\n' "$0" >&2
  exit 2
fi
runner=$1
if [[ ! -d $runner || -L $runner || ! -x ${runner}/bin/Runner.Listener || ! -f ${runner}/config.sh ]]; then
  printf 'not an original unpacked GitHub build runner\n' >&2
  exit 1
fi
shopt -s nullglob
for path in "$runner"/.runner* "$runner"/.credentials* "$runner"/.service \
  "$runner"/.env "$runner"/.path "$runner"/_work "$runner"/jitconfig; do
  if [[ -e $path || -L $path ]]; then
    printf 'GitHub base contains registration, credentials or job workspace: %s\n' "${path##*/}" >&2
    exit 1
  fi
done
