#!/usr/bin/env bash
# Install the dedicated GitLab instance dependencies. Docker's apt signing
# key is verified against the same fingerprint as the GitHub runner images.
set -euo pipefail
apt-get update
apt-get upgrade -y
apt-get install -y --no-install-recommends \
  ca-certificates curl gnupg iptables openssh-server busybox-static tini util-linux
install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
fpr=$(gpg --show-keys --with-colons /etc/apt/keyrings/docker.asc | awk -F: '$1=="fpr"{print $10; exit}')
[[ "$fpr" == 9DC858229FC7DD38854AE2D88D81803C0EBFCD88 ]] || { echo 'Unexpected Docker signing key' >&2; exit 1; }
chmod a+r /etc/apt/keyrings/docker.asc
# shellcheck source=/dev/null
. /etc/os-release
printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu %s stable\n' \
  "$(dpkg --print-architecture)" "$VERSION_CODENAME" > /etc/apt/sources.list.d/docker.list
apt-get update
apt-get install -y --no-install-recommends docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
getent group docker >/dev/null || groupadd --system docker
useradd --uid 1001 --create-home --shell /bin/bash --groups docker gitlab-runner
install -d -m 0700 /etc/gh-runners-gitlab
# No host key is baked into the image. The manager injects a fresh
# host key and a one-instance authorized key before each boot.
rm -f /etc/ssh/ssh_host_*
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
