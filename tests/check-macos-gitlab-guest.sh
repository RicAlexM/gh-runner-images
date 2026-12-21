#!/usr/bin/env bash
# Validate the GitLab guest boot contract using local stand-ins. No Mac VM,
# network, or GitLab registration is needed for this fixture.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bin=$work/bin
mkdir -p "$bin" "$work/share/gh-runners"
cat >"$bin/launchctl" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$LAUNCH_LOG"
[ "${READY:-}" = 1 ] || exit 1
printf 'state = running\n'
STUB
cat >"$bin/sudo" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$SUDO_LOG"
exit 0
STUB
cat >"$bin/killall" <<'STUB'
#!/bin/sh
exit 0
STUB
cat >"$bin/gitlab-runner" <<'STUB'
#!/bin/sh
# Bootstrap checks the helper exists; it never starts or registers it.
exit 1
STUB
chmod 0755 "$bin/"*
run_guest() {
  env -i PATH="$bin:/usr/bin:/bin" HOME="$work" \
    GH_RUNNERS_SHARE="$work/share" GH_RUNNERS_WAIT_SECONDS=1 \
    GH_RUNNERS_GITLAB_RUNNER="$bin/gitlab-runner" GH_RUNNERS_SKIP_SETUP="$work/absent" \
    READY="${1:-}" LAUNCH_LOG="$work/launch.log" SUDO_LOG="$work/sudo.log" \
    bash "$root/macos/start-gitlab.sh"
}
# Bootstrap must refuse to expose SSH before both per-instance keys exist.
if run_guest 1; then
  printf 'unexpected success without keys\n' >&2
  exit 1
fi
[[ ! -e $work/sudo.log ]]
printf 'example-public-key\n' >"$work/share/gh-runners/gitlab-authorized-key"
printf 'example-guest-host-key\n' >"$work/share/gh-runners/gitlab-host-key"
if run_guest 0; then
  printf 'unexpected success without graphical session\n' >&2
  exit 1
fi
[[ ! -e $work/sudo.log ]]
run_guest 1
grep -q -- 'install -m 0600 -o root -g wheel .*gitlab-host-key /var/db/gh-runners/gitlab/ssh_host_key$' "$work/sudo.log"
grep -q -- 'install -m 0644 -o root -g wheel .*gitlab-authorized-key /var/db/gh-runners/gitlab/authorized_keys$' "$work/sudo.log"
grep -q -- '/usr/sbin/sshd -t -f /usr/local/lib/gh-runners/gitlab-sshd_config$' "$work/sudo.log"
grep -q -- '/usr/sbin/sshd -D -e -f /usr/local/lib/gh-runners/gitlab-sshd_config$' "$work/sudo.log"
[[ ! -e $work/share/gh-runners/guest-status ]]
if grep -q 'example-guest-host-key\|example-public-key' "$work/sudo.log"; then
  printf 'bootstrap key appeared in a command log\n' >&2
  exit 1
fi
grep -Fq 'as_root rm -f /etc/ssh/ssh_host_*' "$root/scripts/build-macos-image.sh"
config=$root/macos/gitlab-sshd_config
grep -qx 'PasswordAuthentication no' "$config"
grep -qx 'KbdInteractiveAuthentication no' "$config"
grep -qx 'PermitRootLogin no' "$config"
grep -qx 'AuthenticationMethods publickey' "$config"
grep -qx 'AllowTcpForwarding local' "$config"
grep -qx 'PermitOpen 127.0.0.1:2222' "$config"
grep -qx 'AllowStreamLocalForwarding no' "$config"
grep -qx 'AllowAgentForwarding no' "$config"
grep -qx 'Port 2222' "$config"
python3 - "$root/macos/io.gh-runners.gitlab.guest.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],"rb") as f:
    agent=plistlib.load(f)
assert agent["LimitLoadToSessionType"] == "Aqua"
assert agent["RunAtLoad"] is True
assert agent["ProgramArguments"] == ["/usr/local/lib/gh-runners/start-gitlab.sh"]
PY
printf 'ok\n'
