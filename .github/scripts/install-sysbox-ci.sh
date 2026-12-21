#!/usr/bin/env bash
# Integration test prerequisite on ephemeral GitHub-hosted Linux runners.
# The package is pinned to the release's published SHA-256 for each arch.
set -euo pipefail
version=0.7.2
case "$(uname -m)" in
  x86_64) arch=amd64; sha=50cde0e1124c2f028792ca66ab6b3949730ec38768dca1ef93d669802275ddd9 ;;
  aarch64) arch=arm64; sha=b565c1ae4fbd4df4892e771edf121e4308db5b4699402b45768d00cda52ea2e9 ;;
  *) echo 'Sysbox integration requires amd64 or arm64' >&2; exit 1 ;;
esac
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
file="sysbox-ce_${version}.linux_${arch}.deb"
curl -fsSL --retry 3 -o "$tmp/$file" "https://github.com/nestybox/sysbox/releases/download/v${version}/$file"
printf '%s  %s\n' "$sha" "$tmp/$file" | sha256sum --check --quiet
sudo apt-get -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/ubuntu.sources \
  -o Dir::Etc::sourceparts=- -o APT::Update::Error-Mode=any update -qq
chmod a+rx "$tmp"
sudo apt-get install -y "$tmp/$file"
docker info --format '{{json .Runtimes}}' | jq -e 'has("sysbox-runc")'
