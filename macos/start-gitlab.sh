#!/bin/bash
# The host mounts only this guest's authorized public key and SSH host key,
# read-only. No GitLab registration or manager credentials enter the VM.
# Start SSH only after the graphical user session and testmanagerd are ready.
set -euo pipefail

share=${GH_RUNNERS_SHARE:-/Volumes/My Shared Files}
if [[ -d ${share}/gh-runners ]]; then
  share="${share}/gh-runners"
fi
pub="${share}/gitlab-authorized-key"
host="${share}/gitlab-host-key"
runner=${GH_RUNNERS_GITLAB_RUNNER:-/usr/local/bin/gitlab-runner}
tries=${GH_RUNNERS_WAIT_SECONDS:-90}
if [[ ! $tries =~ ^[1-9][0-9]*$ ]]; then
  tries=90
fi

note() { printf 'gh-runners GitLab guest: %s\n' "$*" >&2; }

ready=0
for ((i = 0; i < tries; i++)); do
  if [[ -s $pub && -s $host && -x $runner ]]; then
    ready=1
    break
  fi
  sleep 1
done
if [[ $ready -ne 1 ]]; then
  note "bootstrap keys or gitlab-runner helper unavailable"
  exit 1
fi

service="gui/$(id -u)/com.apple.testmanagerd"
service_running() {
  local service_info
  service_info=$(launchctl print "$service" 2>/dev/null) || return 1
  grep -E -q '^[[:space:]]*state = running$' <<< "$service_info"
}
ready=0
for ((i = 0; i < tries; i++)); do
  if service_running; then
    ready=1
    break
  fi
  launchctl kickstart "$service" >/dev/null 2>&1 || true
  if service_running; then
    ready=1
    break
  fi
  sleep 1
done
if [[ $ready -ne 1 ]]; then
  note "testmanagerd is not running"
  exit 1
fi

skip=${GH_RUNNERS_SKIP_SETUP:-/usr/local/lib/gh-runners/skip-setup-assistant.sh}
if [[ -x $skip ]]; then
  "$skip" || note "could not mark Setup Assistant seen"
fi
close_setup_assistant() {
  killall "Setup Assistant" >/dev/null 2>&1 || true
  killall SetupAssistantSpringboard >/dev/null 2>&1 || true
}
close_setup_assistant
watch_setup_assistant() {
  while true; do
    sleep 2
    close_setup_assistant
  done
}

# The directory is private to the ephemeral guest; it never points at the
# host share. Keep the host key root-only and its authorization root-owned.
state=/var/db/gh-runners/gitlab
sudo -n install -d -m 0755 -o root -g wheel "$state"
sudo -n install -m 0600 -o root -g wheel "$host" "$state/ssh_host_key"
sudo -n install -m 0644 -o root -g wheel "$pub" "$state/authorized_keys"
sshd_config=/usr/local/lib/gh-runners/gitlab-sshd_config
sudo -n /usr/sbin/sshd -t -f "$sshd_config"
note "starting key-only SSH endpoint"
watch_setup_assistant &
watcher=$!
trap 'kill "$watcher" >/dev/null 2>&1 || true; wait "$watcher" 2>/dev/null || true' EXIT
sudo -n /usr/sbin/sshd -D -e -f "$sshd_config"
