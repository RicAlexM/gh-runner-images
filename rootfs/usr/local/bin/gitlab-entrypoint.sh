#!/usr/bin/env bash
# Disposable guest. The host manager starts this with the Sysbox runtime,
# injects SSH keys into /etc/gh-runners-gitlab, and publishes only SSH on
# host loopback. GitLab credentials live in GitLab Runner on the host.
set -euo pipefail

die() { printf 'gitlab-instance: %s\n' "$*" >&2; exit 1; }

# Never start an inner daemon as host root, including if an operator tries
# this image with ordinary or privileged Docker by mistake.
read -r inside outside count < /proc/self/uid_map
[[ "$inside" == 0 && "$outside" =~ ^[0-9]+$ && "$outside" -gt 0 && "$count" -ge 65536 ]] \
  || die 'requires an isolated, non-host-root user namespace (Sysbox)'
[[ ! -e /var/run/docker.sock ]] || die 'a Docker socket is already present'

config=/etc/gh-runners-gitlab
run=/run/gh-runners-gitlab
[[ -s "$config/authorized_keys" && -s "$config/ssh_host_ed25519_key" ]] || die 'missing per-instance SSH keys'
install -d -m 0700 "$run"
install -d -m 0755 /run/sshd
install -d -o gitlab-runner -g gitlab-runner -m 0700 /home/gitlab-runner/.ssh
install -o gitlab-runner -g gitlab-runner -m 0600 "$config/authorized_keys" /home/gitlab-runner/.ssh/authorized_keys
install -m 0600 "$config/ssh_host_ed25519_key" "$run/ssh_host_ed25519_key"
rm -f "$config/authorized_keys" "$config/ssh_host_ed25519_key"
ssh-keygen -y -f "$run/ssh_host_ed25519_key" >/dev/null || die 'invalid SSH host key'
cat > "$run/sshd_config" <<'SSHD'
Port 22
HostKey /run/gh-runners-gitlab/ssh_host_ed25519_key
PidFile /run/gh-runners-gitlab/sshd.pid
AllowUsers gitlab-runner
AuthorizedKeysFile .ssh/authorized_keys
AuthenticationMethods publickey
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PermitRootLogin no
PermitTTY no
# OpenSSH 9.6 uses the TCP local-forward switch to initialize the shared
# channel permission table (upstream bug 3686). Limit that table to the two
# equivalent Docker Unix-socket paths. Brackets preserve the slash-containing
# path through the PermitOpen host parser; neither is a TCP hostname.
AllowTcpForwarding local
PermitOpen [/var/run/docker.sock]:* [/run/docker.sock]:*
AllowStreamLocalForwarding local
AllowAgentForwarding no
X11Forwarding no
PermitTunnel no
GatewayPorts no
UsePAM yes
LogLevel VERBOSE
SSHD
/usr/sbin/sshd -t -f "$run/sshd_config"

# OpenSSH's forwarding process needs access to this guest-only socket.
# Grant that access through the SSH account's primary group.
dockerd --host=unix:///var/run/docker.sock --group=gitlab-runner >"$run/docker.log" 2>&1 &
engine_pid=$!
ssh_pid=
cleanup() {
  if [[ -n "$ssh_pid" ]]; then kill "$ssh_pid" 2>/dev/null || true; fi
  kill "$engine_pid" 2>/dev/null || true
  wait "$engine_pid" 2>/dev/null || true
  if [[ -n "$ssh_pid" ]]; then wait "$ssh_pid" 2>/dev/null || true; fi
}
trap 'cleanup' EXIT
trap 'exit 143' TERM INT
ready=false
for ((i=0; i<60; i++)); do
  if ! kill -0 "$engine_pid" 2>/dev/null; then
    tail -n 25 "$run/docker.log" >&2
    die 'inner Docker daemon exited'
  fi
  if runuser -u gitlab-runner -- docker info >/dev/null 2>&1; then
    ready=true
    break
  fi
  sleep 1
done
[[ "$ready" == true ]] || die 'inner Docker daemon is not ready'

# Docker info alone does not prove nested container creation works. Smoke
# test with the locally packaged static binary, requiring no registry.
mkdir -p "$run/smoke/bin"
cp "$(command -v busybox)" "$run/smoke/bin/busybox"
tar -C "$run/smoke" -cf "$run/smoke.tar" .
docker import "$run/smoke.tar" gh-runners-smoke:local >/dev/null
runuser -u gitlab-runner -- docker run --rm --network none gh-runners-smoke:local /bin/busybox true \
  || die 'inner Docker cannot launch containers under this runtime'
docker image rm gh-runners-smoke:local >/dev/null
rm -rf "$run/smoke" "$run/smoke.tar"

/usr/sbin/sshd -D -e -f "$run/sshd_config" &
ssh_pid=$!
touch "$run/ready"
wait -n "$engine_pid" "$ssh_pid" || true
cleanup
trap - EXIT
die 'the SSH or Docker service stopped'
