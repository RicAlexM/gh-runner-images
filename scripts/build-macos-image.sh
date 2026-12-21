#!/usr/bin/env bash
# Build a macOS runner VM and push it to ghcr.io/ricalexm/gh-runner-images.
#
# GitHub-hosted runners cannot boot a macOS guest, so this runs on an Apple
# Silicon Mac with Lume installed. The result is an OCI image in the same
# registry as the Linux images. The disk is not committed to git.
#
#   scripts/build-macos-image.sh macos-15
#   scripts/build-macos-image.sh macos-26
#   scripts/build-macos-image.sh macos-15-gitlab
#   scripts/build-macos-image.sh macos-26-gitlab
#
# macos-15 installs macOS 15.6.1 with Lume's sequoia preset and Xcode 26.3,
# the newest Xcode that runs on macOS 15.6.1.
# macos-26 installs macOS 26.6.2 with Lume's tahoe preset and Xcode 27.3,
# which requires macOS 26.6.
# GH_RUNNERS_MACOS_IPSW overrides the restore image with a local file or a URL.
# GH_RUNNERS_XCODE_XIP overrides the Xcode archive with a local file.
# The Mac that runs this must support that release.
# Push uses GHCR_USER and GHCR_TOKEN. When GHCR_TOKEN is empty and gh is
# logged in, the script uses that token and does not print it.
# GH_RUNNERS_IMPORT_LOCAL=1 imports the verified local VM into gh-runners
# after publishing, without downloading the VM from GHCR.
set -euo pipefail

tag=${1:-macos-15}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
registry=ghcr.io
org=ricalexm
image_name=gh-runner-images
# Checked weekly by scripts/check-macos-runner.sh. Bump this and runner_sha
# together when that check reports a newer actions/runner release.
runner_version=2.339.1
runner_sha=7858ee3f0b31047857e4d2a5ab1858ac57dc585152033cc3c806434376826962
# The GitLab helper executes cache/artifact commands inside the ephemeral
# guest. It never registers as a second manager.
gitlab_runner_version=${GH_RUNNERS_GITLAB_RUNNER_VERSION:-19.7.0}
gitlab_runner_sha=${GH_RUNNERS_GITLAB_RUNNER_SHA256:-}
if [[ -z $gitlab_runner_sha && $gitlab_runner_version == 19.7.0 ]]; then
  gitlab_runner_sha=805456f26b95b4ea936ded84688e56abafe882ab25acdaedf7ca7d8b3042c521
fi
password=${GH_RUNNERS_MACOS_PASSWORD:-lume}
provider=github
base_tag=$tag
if [[ $tag == *-gitlab ]]; then
  provider=gitlab
  base_tag=${tag%-gitlab}
fi

die() { printf 'build-macos-image: %s\n' "$*" >&2; exit 1; }

case $base_tag in
  macos-15)
    preset=sequoia
    default_ipsw=https://updates.cdn-apple.com/2025SummerFCS/fullrestores/093-10809/CFD6DD38-DAF0-40DA-854F-31AAD1294C6F/UniversalMac_15.6.1_24G90_Restore.ipsw
    # Xcode 26.3 (17C529). Newest release that runs on macOS 15.6.1.
    # Apple Silicon archive. This pool is arm64.
    macos_build=24G90
    xcode_version=26.3
    xcode_build=17C529
    xcode_file=Xcode_26.3_Apple_silicon.xip
    xcode_url=https://download.developer.apple.com/Developer_Tools/Xcode_26.3/Xcode_26.3_Apple_silicon.xip
    ;;
  macos-26)
    preset=tahoe
    default_ipsw=https://updates.cdn-apple.com/2026SummerFCS/fullrestores/140-75212/A2A24B94-1FC1-45A3-93F7-C51B02AF1F4D/UniversalMac_26.6.2_25G83_Restore.ipsw
    # Xcode 27.3 (27C47). Requires macOS 26.6.
    # Apple publishes one archive for this release, and it is not named Universal.
    macos_build=25G83
    xcode_version=27.3
    xcode_build=27C47
    xcode_file=Xcode_27.3.xip
    xcode_url=https://download.developer.apple.com/Developer_Tools/Xcode_27.3/Xcode_27.3.xip
    ;;
  *) die "tag must be macos-15, macos-26, macos-15-gitlab or macos-26-gitlab" ;;
esac
ipsw=${GH_RUNNERS_MACOS_IPSW:-$default_ipsw}

[[ $(uname -s) == Darwin ]] || die "macOS images are built on a Mac"
command -v lume >/dev/null || die "lume is not installed (https://cua.ai/docs/lume)"
command -v ssh >/dev/null || die "ssh is required"
[[ $tag =~ ^[A-Za-z0-9._-]+$ ]] || die "tag must be letters, numbers, dots, or dashes"
if [[ ${GH_RUNNERS_IMPORT_LOCAL:-0} == 1 ]]; then
  runner_bin=$(command -v gh-runners) || die "local import requires an installed gh-runners controller"
  sudo "$runner_bin" image status "${registry}/${org}/${image_name}:${tag}" >/dev/null \
    || die "local import requires a compatible controller and configured image"
fi

# Build under a fresh local name so the existing template and running
# jobs can remain available while the new guest is installed.
vm="${tag}-build-$(date -u +%Y%m%dT%H%M%S)-$$"

have_vm() {
  lume ls --format json | python3 -c '
import json, sys
name = sys.argv[1]
data = json.load(sys.stdin)
if isinstance(data, dict):
    data = data.get("VMs", data.get("vms", []))
if not isinstance(data, list):
    sys.exit(1)
for vm in data:
    if vm.get("name") == name or vm.get("Name") == name:
        sys.exit(0)
sys.exit(1)
' "$vm"
}

if have_vm; then
  die "build VM ${vm} already exists"
fi

if [[ $ipsw == http://* ]]; then
  die "restore image URL must use HTTPS"
fi
if [[ $ipsw == https://* ]]; then
  cache="${HOME}/.cache/gh-runners"
  mkdir -p "$cache"
  dest="${cache}/${ipsw##*/}"
  if [[ ! -f $dest ]]; then
    printf 'downloading %s\n' "${ipsw##*/}"
    curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fL --retry 5 -C - -o "${dest}.partial" "$ipsw" \
      || die "could not download restore image ${ipsw##*/}"
    mv "${dest}.partial" "$dest"
  fi
  ipsw=$dest
fi

work=$(mktemp -d)
share="${work}/share"
mkdir -p "$share"
# The shared directory has to stay until the VM has stopped. Removing it
# while lume run still has it mounted takes the guest off the network.
cleanup() {
  if [[ -n ${lume_pid:-} ]] && kill -0 "$lume_pid" 2>/dev/null; then
    lume stop "$vm" --force >/dev/null 2>&1 || true
    wait "$lume_pid" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

if [[ $provider == github ]]; then
  archive="${share}/actions-runner-osx-arm64-${runner_version}.tar.gz"
  curl -fsSL -o "$archive" \
    "https://github.com/actions/runner/releases/download/v${runner_version}/actions-runner-osx-arm64-${runner_version}.tar.gz"
  got=$(shasum -a 256 "$archive")
  [[ ${got%% *} == "$runner_sha" ]] || die "runner archive does not match its published SHA-256"
  expected_version=$runner_version
else
  [[ $gitlab_runner_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $gitlab_runner_sha =~ ^[a-f0-9]{64}$ ]] \
    || die "set an explicit GitLab Runner version and SHA-256 for a non-default helper"
  archive="${share}/gitlab-runner"
  curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL -o "$archive" \
    "https://gitlab-runner-downloads.s3.amazonaws.com/v${gitlab_runner_version}/binaries/gitlab-runner-darwin-arm64"
  got=$(shasum -a 256 "$archive")
  [[ ${got%% *} == "$gitlab_runner_sha" ]] || die "GitLab Runner helper does not match its published SHA-256"
  expected_version=$gitlab_runner_version
fi
printf 'installing Xcode %s\n' "$xcode_version"
xip=${GH_RUNNERS_XCODE_XIP:-}
if [[ -z $xip ]]; then
  cache="${HOME}/.cache/gh-runners"
  mkdir -p "$cache"
  xip="${cache}/${xcode_file}"
  if [[ ! -f $xip ]]; then
    printf 'downloading %s\n' "$xcode_file"
    curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fL --retry 5 -o "${xip}.partial" "$xcode_url" \
      || die "could not download ${xcode_file}. Save the archive from a signed-in Apple developer session and set GH_RUNNERS_XCODE_XIP."
    mv "${xip}.partial" "$xip"
  fi
fi
[[ -f $xip ]] || die "Xcode archive ${xip} does not exist"
cp "$xip" "${share}/${xcode_file}"
if [[ $provider == github ]]; then
  install -m 0755 "${root}/macos/start-runner.sh" "${share}/start-runner.sh"
  install -m 0644 "${root}/macos/io.gh-runners.guest.plist" "${share}/io.gh-runners.guest.plist"
else
  install -m 0755 "${root}/macos/start-gitlab.sh" "${share}/start-gitlab.sh"
  install -m 0755 "${root}/macos/gitlab-shell.sh" "${share}/gitlab-shell.sh"
  install -m 0644 "${root}/macos/gitlab-sshd_config" "${share}/gitlab-sshd_config"
  install -m 0644 "${root}/macos/io.gh-runners.gitlab.guest.plist" "${share}/io.gh-runners.gitlab.guest.plist"
fi
install -m 0755 "${root}/macos/skip-setup-assistant.sh" "${share}/skip-setup-assistant.sh"
install -m 0755 "${root}/macos/enable-automation.sh" "${share}/enable-automation.sh"

printf 'creating %s from %s (%s)\n' "$vm" "$ipsw" "$preset"
# Create and set up in two steps. `lume create --unattended` deletes the VM
# when its own SSH client cannot log in. That client can time out even after
# the guest is listening, so a failed check must leave the disk in place.
# The system ssh below is what decides whether setup worked.
lume create "$vm" --ipsw "$ipsw" --cpu 4 --memory 8GB
lume setup "$vm" --unattended "$preset" || true

askpass="${work}/askpass"
cat >"$askpass" <<'EOF'
#!/bin/sh
printf '%s\n' "$GH_RUNNERS_MACOS_PASSWORD"
EOF
chmod 0700 "$askpass"

lume run "$vm" --display none --vnc disabled --shared-dir "$share" &
lume_pid=$!
ip=""
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
  if ip=$(lume get "$vm" --format json 2>/dev/null | python3 -c '
import json, sys
def walk(value):
    if isinstance(value, dict):
        for key, item in value.items():
            if key.lower() in {"ip", "ipaddress"} and isinstance(item, str) and item:
                print(item)
                return True
            if walk(item):
                return True
    elif isinstance(value, list):
        for item in value:
            if walk(item):
                return True
    return False
sys.exit(0 if walk(json.load(sys.stdin)) else 1)
'); then
    [[ -n $ip ]] && break
  fi
  ip=""
  sleep 10
done
[[ -n $ip ]] || die "VM ${vm} did not get an address"

known="${work}/known_hosts"
printf 'waiting for ssh on %s\n' "$ip"
ready=0
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18; do
  if DISPLAY=dummy SSH_ASKPASS="$askpass" SSH_ASKPASS_REQUIRE=force \
    GH_RUNNERS_MACOS_PASSWORD="$password" \
    ssh -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$known" \
    -o PreferredAuthentications=password -o PubkeyAuthentication=no \
    -o ConnectTimeout=8 \
    "lume@${ip}" true; then
    ready=1
    break
  fi
  sleep 10
done
[[ $ready -eq 1 ]] || die "VM ${vm} did not accept ssh"
quoted=$(printf '%q' "$password")
guest_log="${work}/guest.log"
# The lume user can write its home directory, including its LaunchAgents.
# /usr/local belongs to root, and shutdown does too. A closed connection
# after the guest has halted is exit 255, which is success once the marker
# is present.
set +e
DISPLAY=dummy SSH_ASKPASS="$askpass" SSH_ASKPASS_REQUIRE=force \
  GH_RUNNERS_MACOS_PASSWORD="$password" \
  ssh -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$known" \
  -o PreferredAuthentications=password -o PubkeyAuthentication=no \
  "lume@${ip}" "GH_RUNNERS_MACOS_PASSWORD=${quoted} bash -s -- ${macos_build} ${xcode_version} ${xcode_build} ${expected_version} ${provider}" <<'REMOTE' | tee "$guest_log"
set -euo pipefail
expected_os=$1
expected_xcode=$2
expected_xcode_build=$3
expected_runner=$4
provider=$5
[[ $(sw_vers -buildVersion) == "$expected_os" ]] || { printf 'unexpected macOS build\n' >&2; exit 1; }
share="/Volumes/My Shared Files"
if [[ -d ${share}/share ]]; then
  share="${share}/share"
fi
runner_mounted() {
  if [[ $provider == github ]]; then
    compgen -G "${share}/actions-runner-osx-arm64-"*.tar.gz >/dev/null
  else
    [[ -s ${share}/gitlab-runner ]]
  fi
}
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  [[ -d $share ]] && runner_mounted && break
  sleep 2
done
runner_mounted || { printf 'runner binary is not mounted\n' >&2; exit 1; }
compgen -G "${share}/Xcode_"*.xip >/dev/null \
  || { printf 'Xcode archive is not mounted\n' >&2; exit 1; }
as_root() {
  if sudo -n true >/dev/null 2>&1; then
    sudo -n "$@"
  else
    printf '%s\n' "$GH_RUNNERS_MACOS_PASSWORD" | sudo -S -p '' "$@"
  fi
}
as_root install -d /usr/local/lib/gh-runners
install -d -m 0755 /Users/lume/Library/LaunchAgents /Users/lume/Library/Logs
if [[ $provider == github ]]; then
  install -d -o lume -g staff /Users/lume/actions-runner
  tar -xzf "${share}/actions-runner-osx-arm64-"*.tar.gz -C /Users/lume/actions-runner
  chown -R lume:staff /Users/lume/actions-runner
  as_root install -m 0755 "${share}/start-runner.sh" /usr/local/lib/gh-runners/start-runner.sh
  install -m 0644 "${share}/io.gh-runners.guest.plist" /Users/lume/Library/LaunchAgents/io.gh-runners.guest.plist
else
  as_root install -d /usr/local/bin
  as_root install -m 0755 "${share}/gitlab-runner" /usr/local/bin/gitlab-runner
  as_root install -m 0755 "${share}/start-gitlab.sh" /usr/local/lib/gh-runners/start-gitlab.sh
  as_root install -m 0755 "${share}/gitlab-shell.sh" /usr/local/lib/gh-runners/gitlab-shell.sh
  as_root install -m 0644 "${share}/gitlab-sshd_config" /usr/local/lib/gh-runners/gitlab-sshd_config
  install -m 0644 "${share}/io.gh-runners.gitlab.guest.plist" /Users/lume/Library/LaunchAgents/io.gh-runners.gitlab.guest.plist
fi
# as_root feeds sudo its own stdin, so the sudoers line has to be a file.
printf 'lume ALL=(ALL) NOPASSWD: ALL\n' > /tmp/lume-sudoers
as_root install -m 0440 /tmp/lume-sudoers /etc/sudoers.d/lume
as_root visudo -cf /etc/sudoers.d/lume
rm -f /tmp/lume-sudoers
# UI tests need testmanagerd, which macOS starts only in a logged-in GUI
# session. Auto-login opens that session on the next boot, and the
# LaunchAgent starts the runner there. The screen must stay unlocked for
# the whole job.
as_root sysadminctl -autologin set -userName lume -password "$GH_RUNNERS_MACOS_PASSWORD" -adminUser lume -adminPassword "$GH_RUNNERS_MACOS_PASSWORD"
as_root sysadminctl -screenLock off -password "$GH_RUNNERS_MACOS_PASSWORD"
as_root defaults write /Library/Preferences/com.apple.screensaver loginWindowIdleTime -int 0
defaults write com.apple.screensaver askForPassword -int 0
defaults write com.apple.screensaver idleTime -int 0
as_root pmset -a sleep 0 displaysleep 0 disksleep 0
as_root /usr/sbin/DevToolsSecurity -enable
# DevToolsSecurity is the older developer-mode switch. XCTest then asks for
# the admin password before it will drive the UI. Answer that once, here,
# so a job does not sit on the prompt until Xcode gives up.
"${share}/enable-automation.sh"
# The per-user Setup Assistant opens after auto-login and stays in front of
# UI tests. Mark every screen seen for lume and for accounts created later,
# and keep the script so a job can do it again if a newer macOS adds a screen.
as_root install -m 0755 "${share}/skip-setup-assistant.sh" /usr/local/lib/gh-runners/skip-setup-assistant.sh
"${share}/skip-setup-assistant.sh"
# A job has nobody to click a dialog. These are the ones a fresh guest
# raises: the quarantine warning, Software Update, and Crash Reporter.
# Crash reports still land in DiagnosticReports.
# spctl --global-disable is not one of them. Since macOS 15 it only reveals
# an "Anywhere" control and tells the operator to confirm it in System
# Settings, then exits non-zero. That confirmation cannot be finished over
# ssh, and a failing call here stops the build before Xcode is installed.
defaults write com.apple.LaunchServices LSQuarantine -bool false
as_root defaults write /Library/Preferences/com.apple.LaunchServices LSQuarantine -bool false
as_root defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled -bool false
as_root defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload -bool false
as_root defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false
as_root defaults write /Library/Preferences/com.apple.SoftwareUpdate CriticalUpdateInstall -bool false
defaults write com.apple.CrashReporter DialogType none
as_root defaults write /Library/Preferences/com.apple.CrashReporter DialogType none
cd /Users/lume
xip --expand "${share}/Xcode_"*.xip
[[ -d /Users/lume/Xcode.app ]] || { printf 'xip did not produce Xcode.app\n' >&2; exit 1; }
as_root mv /Users/lume/Xcode.app /Applications/Xcode.app
as_root xcode-select -s /Applications/Xcode.app
as_root xcodebuild -license accept
as_root xcodebuild -runFirstLaunch
xcode_info=$(xcodebuild -version)
printf '%s\n' "$xcode_info"
[[ "$xcode_info" == "Xcode $expected_xcode"$'\n'"Build version $expected_xcode_build" ]] \
  || { printf 'unexpected Xcode version or build\n' >&2; exit 1; }
if [[ $provider == github ]]; then
  [[ $(/Users/lume/actions-runner/bin/Runner.Listener --version) == "$expected_runner" ]] \
    || { printf 'unexpected runner version\n' >&2; exit 1; }
else
  [[ $(/usr/local/bin/gitlab-runner --version | awk '$1=="Version:" {print $2}') == "$expected_runner" ]] \
    || { printf 'unexpected GitLab Runner helper version\n' >&2; exit 1; }
  # Seal the image before shutdown. Never expose the known setup password
  # on the network after cloning. The dedicated endpoint is started only by
  # the Aqua bootstrap agent after obtaining new per-instance keys.
  printf 'DenyUsers *\n' >/tmp/gh-runners-disabled-sshd.conf
  as_root install -m 0644 /tmp/gh-runners-disabled-sshd.conf /etc/ssh/sshd_config
  rm -f /tmp/gh-runners-disabled-sshd.conf
  as_root launchctl disable system/com.openssh.sshd
  rm -f /Users/lume/.ssh/authorized_keys
fi
printf 'guest setup complete\n'
as_root shutdown -h +1
REMOTE
status=${PIPESTATUS[0]}
set -e
if [[ $status -ne 0 && $status -ne 255 ]]; then
  die "guest setup failed"
fi
grep -q 'guest setup complete' "$guest_log" || die "guest setup failed"
for ((i = 0; i < 120; i++)); do
  if ! kill -0 "$lume_pid" 2>/dev/null; then
    break
  fi
  sleep 2
done
if kill -0 "$lume_pid" 2>/dev/null; then
  die "VM ${vm} did not shut down"
fi
wait "$lume_pid" 2>/dev/null || true

bash "$root/scripts/publish-macos-image.sh" \
  "$registry" "$org" "$image_name" "$tag" "$vm"
